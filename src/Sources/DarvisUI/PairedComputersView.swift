import SwiftUI
import DarvisCore

public struct PairedComputersView: View {
    @Bindable private var pairing: PhonePairing
    @State private var removing: PairedComputer?
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { DarvisTheme.accent(for: scheme) }

    private let showsTitle: Bool

    public init(pairing: PhonePairing, showsTitle: Bool = true) { self.pairing = pairing; self.showsTitle = showsTitle }

    public var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.section.value) {
            if showsTitle {
                Text("컴퓨터 연결").font(.title2.weight(.medium))
            }
            if pairing.computers.isEmpty {
                VStack(spacing: DarvisSpace.roomy.value) {
                    Image(systemName: "desktopcomputer").font(.largeTitle.weight(.light)).foregroundStyle(.darvisSecondary)
                    Text("연결된 Mac 없음").font(.headline)
                }.frame(maxWidth: .infinity).darvisPadding(.section).darvisCardSurface()
            } else {
                VStack(spacing: DarvisSpace.compact.value) {
                    ForEach(pairing.macs) { computer in
                        HStack(spacing: 0) {
                            Button { pairing.select(computer.id) } label: {
                                HStack(spacing: DarvisSpace.roomy.value) {
                                    Image(systemName: "desktopcomputer")
                                        .font(.system(size: DarvisTextSize.display.value, weight: .light))
                                        .foregroundStyle(.darvisSecondary).frame(width: 36)
                                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                                        Text(verbatim: computer.name).font(.headline).foregroundStyle(.primary)
                                        Text(verbatim: computer.address).font(.caption).foregroundStyle(.darvisSecondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    if !pairing.canChangeComputer {
                                        Image(systemName: "lock").font(.caption).foregroundStyle(.darvisSecondary)
                                    }
                                    if computer.id == pairing.selectedID {
                                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(accent)
                                    } else if pairing.selectedID == nil {
                                        Image(systemName: "circle").foregroundStyle(.darvisSecondary)
                                    }
                                }.darvisPadding(.vertical, .regular).darvisPadding(.leading, .regular).darvisPadding(.trailing, .tight)
                                    .contentShape(Rectangle())
                            }
                            #if os(iOS)
                            .buttonStyle(.phoneRow(cornerRadius: DarvisRadius.field.value))
                            #else
                            .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.field.value))
                            #endif
                            .disabled(!pairing.canChangeComputer)
                            .accessibilityLabel("\(computer.name), \(computer.address)")
                            .accessibilityValue(computer.id == pairing.selectedID ? "선택됨" : "선택 안 됨")
                            .accessibilityHint("이 Mac의 대화와 작성 중인 글을 엽니다")
                            Button { removing = computer } label: {
                                Image(systemName: "minus.circle").foregroundStyle(.darvisSecondary)
                                    .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum).contentShape(Rectangle())
                            }
                            .buttonStyle(.darvisPress)
                            .disabled(!pairing.canChangeComputer)
                            .accessibilityLabel("\(computer.name), \(computer.address) 목록에서 지우기")
                        }.darvisPadding(.trailing, .tight)
                            .darvisSelectionSurface(selected: computer.id == pairing.selectedID)
                    }
                }
                if let hub = pairing.agentHub {
                    VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                        Text("에이전트 허브").font(.callout.weight(.medium)).foregroundStyle(.darvisSecondary)
                        HStack(spacing: DarvisSpace.roomy.value) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 24, weight: .light)).foregroundStyle(.darvisSecondary).frame(width: 36)  // design-ok:
                            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                                Text(verbatim: hub.name).font(.headline)
                                Text(verbatim: hub.address).font(.caption).foregroundStyle(.darvisSecondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Button { removing = hub } label: {
                                Image(systemName: "minus.circle").foregroundStyle(.darvisSecondary)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.darvisPress)
                            .disabled(!pairing.canChangeComputer)
                            .accessibilityLabel("\(hub.name), \(hub.address) 목록에서 지우기")
                        }
                        .darvisPadding(.vertical, .regular).darvisPadding(.leading, .regular).darvisPadding(.trailing, .tight)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("에이전트 허브 \(hub.name), \(hub.address)")
                        .darvisSelectionSurface(selected: false)
                    }
                }
            }
            if pairing.isBusy {
                HStack(spacing: DarvisSpace.regular.value) { ProgressView(); Text("Mac 확인하는 중") }.font(.callout)
                Button("연결 취소") { pairing.cancelPairing() }
                    .frame(minHeight: 44)
                    .buttonStyle(.bordered)
            }
            if let error = pairing.error {
                Text(error).font(.callout).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently)
                if pairing.needsRestore {
                    Button("다시 시도", systemImage: "arrow.clockwise") { pairing.restore() }
                        .frame(minHeight: 44)
                        .buttonStyle(.bordered)
                }
            }
        }
        .confirmationDialog("이 컴퓨터를 목록에서 지울까요?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            if let computer = removing {
                Button("목록에서 지우기", role: .destructive) { pairing.remove(computer.id); removing = nil }
            }
        } message: {
            if let computer = removing {
                Text("\(computer.name) · \(computer.address)\n저장한 연결·안 보낸 글 삭제 · Mac 작업은 계속")
            }
        }
    }
}
