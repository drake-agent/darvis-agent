import SwiftUI
import DarvisCore

package struct PRLineOfferCard: View {
    @Bindable var model: DarvisViewModel
    let offer: PRLineOffer
    package init(model: DarvisViewModel, offer: PRLineOffer) { self.model = model; self.offer = offer }

    package var body: some View {
        let route = model.prLineDestination(offer)
        let worker = model.prLineWorker(route)
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "text.line.first.and.arrowtriangle.forward").imageScale(.small).accessibilityHidden(true)
                Text(verbatim: "PR 줄 메모 · \(offer.line.target.label)").font(.caption.weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white.opacity(0.6))
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text(verbatim: "\(offer.line.path) · \(offer.line.line)번째 줄 (\(offer.line.side == .new ? "새 버전" : "이전 버전"))")
                    .font(.caption.monospaced()).lineLimit(1).truncationMode(.head)
                    .foregroundStyle(.white.opacity(0.82))
                Text(verbatim: offer.words).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white)
            }
            Text(verbatim: destination(route, worker: worker)).font(.caption).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(.white.opacity(0.6))
            let id = offer.id
            let primary: DecisionAction? = worker != nil
                ? DecisionAction(isAfterDone(route) ? "끝나고 보내기" : "에이전트에게 보내기", shortcut: .defaultAction,
                                 isEnabled: !offer.working) { model.sendPRLine(id) }
                : canComment ? DecisionAction("PR에 코멘트 달기", isEnabled: !offer.working) { model.commentPRLine(id) } : nil
            DecisionButtons(small: true,
                            links: [DecisionAction("취소", shortcut: .cancelAction) { model.dismissPRLine(id) }],
                            secondary: [DecisionAction("그냥 묻기", isEnabled: !offer.working) { model.askPRLine(id) }],
                            primary: primary,
                            leading: { EmptyView() },
                            accessory: { if offer.working { ProgressView().controlSize(.small) } })
            if let problem = offer.problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(DarvisTheme.error(for: .dark))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .padding(.horizontal, DarvisTheme.notchInset)
        .darvisPadding(.vertical, .tight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("PR 줄 메모")
    }

    private var canComment: Bool { model.postPRLineComment != nil && !offer.commentLocked }

    private func isAfterDone(_ route: PRLineNote.Route) -> Bool {
        if case .worker(_, true) = route { true } else { false }
    }

    private func destination(_ route: PRLineNote.Route, worker: TaskRecord?) -> String {
        switch route {
        case .worker(_, let afterDone) where worker != nil:
            return "받을 에이전트 · \(worker!.title) · \(afterDone ? "끝나고 하기" : "지금 끼어들기")"
        case .shared:
            return PRLineNote.sharedWorkers + (canComment ? " · GitHub에 코멘트로 남길까요?" : "")
        default:
            return PRLineNote.noWorker + (canComment ? " · GitHub에 코멘트로 남길까요?" : "")
        }
    }
}
