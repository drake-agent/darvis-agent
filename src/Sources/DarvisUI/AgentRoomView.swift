import Foundation
import SwiftUI
import DarvisCore

@MainActor
@Observable
public final class AgentRoomStore {
    public var composer = AgentRoomComposer()
    public var showsRoom = false
    public var showsCanvas = false
    public internal(set) var sending = false
    public init() {}

    public func send(model: DarvisViewModel) async {
        guard !sending, let plan = composer.plan(members: model.roomMembers) else { return }
        sending = true
        defer { sending = false }
        let at = Date()
        let outcome: AgentRoomSendOutcome
        switch plan {
        case .lead(_, let words):
            outcome = await model.sendRoomLine(words)
        case .specialist(let member, let words):
            let id = model.startRoomJob(member, words)
            outcome = composer.specialistOutcome(jobID: id, failed: id.flatMap { model.callJobs.job($0) }?.state == .failed)
        }
        composer.finish(plan, outcome, at: at)
    }
}

extension DarvisViewModel {
    package var roomMembers: [AgentRoomMember] { AgentRoom.members(callJobs.botCatalog) }

    package func roomThread(_ room: AgentRoomStore) -> [AgentRoomLine] {
        AgentRoom.thread(posts: room.composer.posts, jobs: callJobs.jobs, tasks: tasks, members: roomMembers,
                         hiddenJobIDs: room.composer.refusedJobIDs)
    }

    package func startRoomJob(_ member: AgentRoomMember, _ text: String) -> String? {
        guard let draft = try? CallJobDraft(text: text, catalog: callJobs.botCatalog, botID: member.id,
                                            codingFolder: projectPath.isEmpty ? nil : projectPath) else { return nil }
        return launchCallJob(draft: draft)
    }

    package func sendRoomLine(_ text: String) async -> AgentRoomSendOutcome {
        guard !isBusy, !showCodexPrompt, !showWorkPlan else { return .notSent }
        let savedDraft = draft, savedPictures = pendingAttachments, savedError = errorMessage
        draft = text
        pendingAttachments = []
        send(timingID: UUID(), fromRoom: true)
        let prompt = showCodexPrompt || busy == .codingPrompt
        let requestID = busy == .sending ? pendingRequest?.requestID : nil
        draft = savedDraft
        pendingAttachments = savedPictures
        if prompt { return .promptWindow }
        guard let requestID else { errorMessage = savedError; return .notSent }
        await sendTask?.value
        guard lastSubmittedRequestID == requestID, let taskID = lastSubmittedTaskID,
              let record = tasks.first(where: { $0.id == taskID }) else { return .notSent }
        return .sent(jobID: nil, lead: AgentRoomLeadRequest(requestID: requestID, task: record))
    }
}

public struct AgentRoomView: View {
    private let model: DarvisViewModel
    @Bindable private var room: AgentRoomStore
    @FocusState private var focused: Bool
    @State private var hoveredLine: AgentRoomLine.ID?

    public init(model: DarvisViewModel, room: AgentRoomStore) {
        self.model = model
        self.room = room
    }

    public var body: some View {
        let members = model.roomMembers
        let lines = model.roomThread(room)
        VStack(spacing: 0) {
            if lines.isEmpty {
                empty(members)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                            let ids = Set(lines.map(\.id))
                            ForEach(lines) { line in
                                if line.kind == .handoff, let parent = line.replyTo, ids.contains(parent) {
                                    EmptyView()
                                } else if line.kind == .handoff {
                                    receiptLine(line).id(line.id)
                                } else {
                                    row(line, receipts: lines.filter { $0.kind == .handoff && $0.replyTo == line.id }).id(line.id)
                                }
                            }
                        }
                        .darvisPadding(.horizontal, .loose).darvisPadding(.vertical, .roomy)
                    }
                    .onChange(of: lines.last?.id) { _, last in if let last { proxy.scrollTo(last, anchor: .bottom) } }
                }
            }
            Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
            composer(members: members, lines: lines)
        }
    }

    private func empty(_ members: [AgentRoomMember]) -> some View {
        VStack(spacing: DarvisSpace.compact.value) {
            Text("에이전트 방").font(.title3.weight(.medium))
            Text("글 없음 · @이름이나 답장으로 받는 쪽 고르기")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: DarvisSpace.tight.value) { ForEach(members) { badge($0.name, lead: $0.isLead) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func badge(_ name: String, lead: Bool = false, me: Bool = false) -> some View {
        Text(name).font(.caption.weight(.semibold))
            .darvisPadding(.horizontal, .compact).padding(.vertical, 3)  // design-ok:
            .background(Capsule().fill(me ? Color.white.opacity(0.18) : (lead ? Color.accentColor.opacity(0.45) : Color.teal.opacity(0.4))))
    }

    private func receiptLine(_ line: AgentRoomLine) -> some View {
        Label(line.text, systemImage: "checkmark.circle")
            .font(.caption).foregroundStyle(.secondary)
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
    }

    private func row(_ line: AgentRoomLine, receipts: [AgentRoomLine] = []) -> some View {
        let me = line.authorID == nil
        return HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
            if line.replyTo != nil {
                Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.tertiary).darvisPadding(.top, .tight)
            }
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                HStack(spacing: DarvisSpace.tight.value) {
                    badge(line.authorName, lead: line.authorID == BotCatalog.darvisID, me: me)
                    if let to = line.addressee {
                        Text("→ \(to.name)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button { room.composer.replyTo = line.replyTarget; focused = true } label: {
                        Image(systemName: "arrowshape.turn.up.left").font(.caption).foregroundStyle(.secondary)
                            .frame(minWidth: 24, minHeight: 24).contentShape(Rectangle())  // design-ok:
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .opacity(hoveredLine == line.id ? 1 : 0)
                    #endif
                    .help("답장")
                    .accessibilityLabel("\(line.authorName)에게 답장")
                }
                Text(line.text).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                ForEach(receipts) { receipt in
                    Label(receipt.text, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            .darvisPadding(.compact)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(.white.opacity(me ? 0.10 : 0.05)))
        }
        .padding(.leading, line.replyTo != nil ? DarvisSpace.regular.value : 0)
        .onHover { inside in
            if inside { hoveredLine = line.id } else if hoveredLine == line.id { hoveredLine = nil }
        }
        .contextMenu { Button("답장") { room.composer.replyTo = line.replyTarget; focused = true } }
    }

    private func composer(members: [AgentRoomMember], lines: [AgentRoomLine]) -> some View {
        let picker = AgentRoom.pickerOptions(room.composer.text, members: members)
            ?? (room.composer.notice == AgentRoom.askWho ? AgentRoom.pickable(members) : nil)
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if let notice = room.composer.notice {
                Label(notice, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
            }
            if let picker {
                HStack(spacing: DarvisSpace.tight.value) {
                    Text("받는 쪽").font(.caption).foregroundStyle(.secondary)
                    if picker.isEmpty { Text("맞는 이름 없음").font(.caption).foregroundStyle(.secondary) }
                    ForEach(picker) { member in
                        Button {
                            room.composer.text = AgentRoom.pick(member, in: room.composer.text)
                            if room.composer.notice == AgentRoom.askWho { room.composer.notice = nil }
                            focused = true
                        } label: { badge("@" + member.name, lead: member.isLead) }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let reply = room.composer.replyTo {
                let original = lines.first { $0.id == reply.lineID }
                HStack(spacing: DarvisSpace.tight.value) {
                    Image(systemName: "arrowshape.turn.up.left").font(.caption)
                    Text("답장 · \(original?.authorName ?? "글") · \(original?.text ?? "")").font(.caption).lineLimit(1)
                    Spacer(minLength: 4)
                    Button { room.composer.replyTo = nil } label: { Image(systemName: "xmark").font(.caption) }
                        .buttonStyle(.plain).accessibilityLabel("답장 취소")
                }
                .foregroundStyle(.secondary)
            }
            HStack(spacing: DarvisSpace.compact.value) {
                TextField("@이름으로 받는 쪽 고르기", text: $room.composer.text, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).focused($focused)
                    .disabled(room.sending)
                    .onSubmit(sendNow)
                Button(action: sendNow) {
                    Image(systemName: room.sending ? "ellipsis" : "arrow.up").font(.body.weight(.semibold))
                        .frame(width: 28, height: 28).background(Circle().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
                .disabled(room.sending || room.composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("보내기")
            }
            .darvisPadding(.compact)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(.white.opacity(0.08)))
        }
        .darvisPadding(.roomy)
    }

    private func sendNow() {
        Task { await room.send(model: model) }
    }
}
