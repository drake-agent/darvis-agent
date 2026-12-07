import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

private enum MemoInk {
    static let primary = CallPalette.star
    static let secondary = CallPalette.silver
    static let tertiary = CallPalette.dim
    static let card = DarvisTheme.notchSurface
    static let edge = CallPalette.line
    static let chip = CallPalette.graphite
    static let red = DarvisTheme.error(for: .dark)
    static let warning = DarvisTheme.attention(for: .dark)
}

struct ThoughtMemoScreen: View {
    @Bindable var center: ThoughtCenter
    var onClose: () -> Void
    @State private var confirmDiscard = false
    @State private var meetingConfirm: String?
    @State private var confirmDelete: UUID?
    @State private var echoExpanded = false
    @State private var transcriptExpanded: Bool
    @State private var liveTranscriptExpanded = false

    init(center: ThoughtCenter, onClose: @escaping () -> Void, expandsTranscript: Bool = false, meetingConfirm: String? = nil) {
        self.center = center
        self.onClose = onClose
        _transcriptExpanded = State(initialValue: expandsTranscript)
        _meetingConfirm = State(initialValue: meetingConfirm)
    }

    private var selected: ThoughtRecord? { center.selectedID.flatMap { id in center.records.first { $0.id == id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            header
            if let notice = center.notice {
                Text(notice).font(.caption).foregroundStyle(MemoInk.warning).lineLimit(2)
            }
            if center.screenRecordingRefused, !center.isRecording { screenRefusal }
            if let engine = meetingConfirm, !center.isRecording { meetingConfirmCard(engine) }
            if center.isRecording, let started = center.recordingStartedAt { recordingCard(started) }
            ScrollView {
                if center.isRecordingMeeting {
                    VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                        liveMeetingCopilotSection
                        list
                    }
                } else if let record = selected, record.status != .recording {
                    detail(record)
                } else {
                    list
                }
            }
            .scrollIndicators(.never)
        }
        .onChange(of: center.selectedID) { center.stopPlayback() }
        .onDisappear { center.stopPlayback() }
        .foregroundStyle(MemoInk.primary)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Button {
                if selected != nil, selected?.status != .recording { center.selectedID = nil; echoExpanded = false } else { onClose() }
            } label: {
                Image(systemName: "chevron.left").font(.body.weight(.medium)).foregroundStyle(MemoInk.secondary)
                    .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selected != nil ? "메모 목록으로" : "대화로 돌아가기")
            Text("메모").font(.headline)
            Spacer(minLength: 8)
            if center.isStartingMeeting {
                ProgressView().controlSize(.small)
                Text("회의 녹음 여는 중").font(.callout).foregroundStyle(MemoInk.secondary)
            } else if !center.isRecording, selected == nil {
                Button { center.start() } label: {
                    Label("생각 녹음", systemImage: "record.circle")
                        .font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .roomy).frame(minHeight: 32)
                        .background(Capsule().fill(MemoInk.chip))
                        .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }
                .buttonStyle(.darvisPress)
                .help("생각 녹음 (\(ThoughtShortcutCenter.shared.current.display))")
                Button { meetingConfirm = center.meetingEngine } label: {
                    Label("회의 녹음", systemImage: "person.2.wave.2")
                        .font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .roomy).frame(minHeight: 32)
                        .background(Capsule().fill(MemoInk.chip))
                        .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }
                .buttonStyle(.darvisPress)
                .help("회의 녹음 · 내 마이크와 다른 앱 소리")
            }
        }
    }

    private func meetingConfirmCard(_ engine: String) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("회의를 녹음할까요?").font(.headline)
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                fact("person.2.wave.2", "다른 참석자 목소리 · 이 Mac의 다른 앱 소리 녹음")
                fact("megaphone", "참석자에게 먼저 알리기")
                fact("lock", "소리·메모는 지울 때까지 이 Mac에만 저장")
                fact("text.bubble", Self.engineFact(engine))
                fact("sparkles", "정리 → 설정의 대화 모델")
            }
            HStack(spacing: DarvisSpace.compact.value) {
                Spacer(minLength: 0)
                Button("취소") { meetingConfirm = nil }
                    .buttonStyle(.darvisLink(tall: true, tint: MemoInk.secondary))
                Button {
                    meetingConfirm = nil
                    center.startMeeting(consent: true, engine: engine)
                } label: {
                    Text("알리고 시작").font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .roomy).frame(minHeight: 32)
                        .background(Capsule().fill(MemoInk.primary)).foregroundStyle(DarvisTheme.notchCanvas)
                        .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }
                .buttonStyle(.darvisPress)
                .accessibilityHint("참석자에게 알린 뒤 회의 녹음 시작")
            }
        }
        .darvisPadding(.regular)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(MemoInk.card))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(MemoInk.edge))
    }

    static func engineFact(_ engine: String) -> String {
        engine == ThoughtEngine.whisper
            ? "받아쓰기 → \(ThoughtEngine.title(engine)) · 30초씩 \(MachineRegistry.name(for: .localModel))로 전송" : "받아쓰기 → 이 Mac"
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        Label { Text(verbatim: text).font(.callout).foregroundStyle(MemoInk.secondary) } icon: {
            Image(systemName: symbol).font(.caption).foregroundStyle(MemoInk.tertiary).frame(width: 18)
        }
    }

    private var screenRefusal: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Label("화면 및 시스템 오디오 녹음 권한 필요", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium)).foregroundStyle(MemoInk.warning)
            Text("설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음").font(.caption).foregroundStyle(MemoInk.secondary)
            HStack(spacing: DarvisSpace.compact.value) {
                Button { center.openScreenRecordingSettings() } label: {
                    Text("설정 열기").font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .roomy).frame(minHeight: 32)
                        .background(Capsule().fill(MemoInk.chip))
                        .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }
                .buttonStyle(.darvisPress)
                Button("닫기") { center.screenRecordingRefused = false }
                    .buttonStyle(.darvisLink(tall: true, tint: MemoInk.secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .darvisPadding(.regular)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(MemoInk.card))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(MemoInk.edge))
    }

    private func recordingCard(_ started: Date) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Circle().fill(MemoInk.red).frame(width: 9, height: 9)
                TimelineView(.periodic(from: started, by: 1)) { context in
                    Text(verbatim: (center.isRecordingMeeting ? "회의 녹음 중 · " : "녹음 중 · ") + ThoughtRecord.clock(context.date.timeIntervalSince(started)))
                        .font(.callout.weight(.medium)).monospacedDigit()
                }
                Spacer(minLength: 8)
                Button { center.stop() } label: {
                    Text("멈추고 정리").font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .roomy).frame(minHeight: 32)
                        .background(Capsule().fill(MemoInk.primary)).foregroundStyle(DarvisTheme.notchCanvas)
                        .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }.buttonStyle(.darvisPress)
                if !confirmDiscard {
                    Button("취소") { confirmDiscard = true }
                        .buttonStyle(.darvisLink(tall: true, tint: MemoInk.secondary))
                }
            }
            if let problem = center.records.first(where: { $0.id == center.recordingID })?.recordingProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(MemoInk.warning)
            }
            if confirmDiscard {
                HStack(spacing: DarvisSpace.compact.value) {
                    Text("녹음을 버릴까요? 휴지통으로 이동").font(.caption).foregroundStyle(MemoInk.secondary)
                    Spacer(minLength: 4)
                    Button("계속 녹음") { confirmDiscard = false }
                        .buttonStyle(.darvisLink(tall: true, tint: MemoInk.secondary))
                    Button("버리기") { confirmDiscard = false; center.discard() }
                        .buttonStyle(.darvisLink(tall: true, tint: MemoInk.red))
                }
            }
        }
        .darvisPadding(.regular)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(MemoInk.card))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(MemoInk.edge))
    }

    private var liveMeetingCopilotSection: some View {
        let copilot = center.liveCopilot
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Label("회의 어시스턴트", systemImage: "sparkles")
                    .font(.callout.weight(.semibold))
                Text("무음")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MemoInk.secondary)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .hairline)
                    .background(Capsule().fill(MemoInk.chip))
                if copilot.runningCount > 0 {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 0)
                Button {
                    MeetingHUDController.shared.isCollapsed = false
                    MeetingHUDController.shared.show()
                } label: {
                    Text("플로팅 창")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MemoInk.primary)
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(MemoInk.chip))
                        .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    center.setMeetingProactive(!copilot.proactiveEnabled)
                } label: {
                    Text(copilot.proactiveEnabled ? "자동 제안 켬" : "자동 제안 끔")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(copilot.proactiveEnabled ? MemoInk.primary : MemoInk.tertiary)
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(MemoInk.chip))
                        .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let saveError = copilot.saveError {
                Label("저장 실패 · \(saveError)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(MemoInk.warning)
                    .lineLimit(2)
            }

            if let confirmation = copilot.instantConfirmation, !confirmation.isEmpty {
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(DarvisTheme.accent(for: .dark))
                    Text(verbatim: confirmation)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(MemoInk.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .darvisPadding(.horizontal, .regular)
                .darvisPadding(.vertical, .compact)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(MemoInk.chip))
            }

            if copilot.visibleCards.isEmpty {
                Text("확인해놔 · 카드 만들어놔 · 자동 조사 및 초안")
                    .font(.caption)
                    .foregroundStyle(MemoInk.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    ForEach(copilot.visibleCards) { card in
                        copilotCardRow(card, recordID: center.recordingID)
                    }
                }
            }

            if !copilot.transcript.isEmpty {
                DisclosureGroup(isExpanded: $liveTranscriptExpanded) {
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        ForEach(copilot.transcript.suffix(6)) { line in
                            HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                                Text(verbatim: line.speaker.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(line.speaker == .me ? DarvisTheme.accent(for: .dark) : MemoInk.tertiary)
                                Text(verbatim: line.text)
                                    .font(.caption)
                                    .foregroundStyle(MemoInk.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .darvisPadding(.top, .tight)
                } label: {
                    Text("실시간 대화 (\(copilot.transcript.count))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MemoInk.secondary)
                }
                .tint(MemoInk.secondary)
            }
        }
        .darvisPadding(.regular)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(MemoInk.card))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(MemoInk.edge))
    }

    private func copilotCardRow(_ card: MeetingActionCard, recordID: UUID?) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Label(card.kind.label, systemImage: card.kind.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(card.kind == .draft ? DarvisTheme.accent(for: .dark) : MemoInk.secondary)
                if let target = card.draftTarget {
                    Text(verbatim: target.label)
                        .font(.caption)
                        .foregroundStyle(MemoInk.tertiary)
                }
                Spacer(minLength: 0)
                if card.state == .running {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(verbatim: card.state.label)
                        .font(.caption)
                        .foregroundStyle(card.state == .failed ? MemoInk.warning : MemoInk.tertiary)
                }
            }

            Text(verbatim: card.title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(MemoInk.primary)

            if let liveStep = card.liveStep, card.state == .running {
                Text(verbatim: liveStep)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DarvisTheme.accent(for: .dark))
                    .lineLimit(1)
            } else if !card.body.isEmpty {
                Text(verbatim: card.body)
                    .font(.callout)
                    .foregroundStyle(MemoInk.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: DarvisSpace.compact.value) {
                if card.canApprove {
                    Button {
                        center.approveCopilotDraft(card, recordID: recordID)
                    } label: {
                        Text("승인")
                            .font(.caption.weight(.semibold))
                            .darvisPadding(.horizontal, .regular)
                            .darvisPadding(.vertical, .tight)
                            .background(Capsule().fill(MemoInk.primary))
                            .foregroundStyle(DarvisTheme.notchCanvas)
                            .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                    }
                    .buttonStyle(.darvisPress)
                }
                if !card.body.isEmpty || !(card.draftPayload ?? "").isEmpty {
                    Button("복사") { center.copyCopilotCard(card) }
                        .buttonStyle(.darvisLink(small: true, tall: true, tint: MemoInk.secondary))
                }
                Spacer(minLength: 0)
                Button("닫기") { center.dismissCopilotCard(card.id, recordID: recordID) }
                    .buttonStyle(.darvisLink(small: true, tall: true, tint: MemoInk.tertiary))
            }
        }
        .darvisPadding(.regular)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(MemoInk.chip))
    }

    @ViewBuilder private var list: some View {
        let finished = center.records.filter { $0.id != center.recordingID }
        if finished.isEmpty {
            Text("메모 없음").font(.callout.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .darvisPadding(.top, .compact)
        } else {
            LazyVStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                ForEach(finished) { record in
                    Button { center.selectedID = record.id; echoExpanded = false } label: { row(record) }
                        .buttonStyle(.darvisPress)
                }
            }
        }
    }

    private func row(_ record: ThoughtRecord) -> some View {
        HStack(alignment: .center, spacing: DarvisSpace.regular.value) {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text(verbatim: Self.summary(record)).font(.callout).lineLimit(1)
                Text(verbatim: "\(Self.date(record.startedAt)) · \(ThoughtRecord.clock(record.duration))")
                    .font(.caption).foregroundStyle(MemoInk.tertiary).monospacedDigit()
            }
            Spacer(minLength: 8)
            if record.isMeeting { meetingBadge }
            statusChip(record)
            Image(systemName: "chevron.right").font(.callout).foregroundStyle(MemoInk.tertiary)
        }
        .darvisPadding(.horizontal, .regular).frame(minHeight: 52)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(MemoInk.card))
        .contentShape(Rectangle())
    }

    private var meetingBadge: some View {
        Text("회의").font(.callout.weight(.medium)).foregroundStyle(MemoInk.primary)
            .darvisPadding(.horizontal, .compact).frame(height: 20)
            .background(Capsule().fill(MemoInk.chip))
    }

    private func statusChip(_ record: ThoughtRecord) -> some View {
        let working = center.processing.contains(record.id) || record.status.isWorking
        let text = record.status == .done ? "메모 \(record.organized?.memos.count ?? 0)" : record.status.title
        let color = record.status.isFailed ? MemoInk.warning : MemoInk.secondary
        return HStack(spacing: DarvisSpace.tight.value) {
            if working { ProgressView().controlSize(.mini) }
            Text(verbatim: text).font(.callout.weight(.medium))
        }
        .foregroundStyle(color)
        .darvisPadding(.horizontal, .compact).frame(height: 20)
        .background(Capsule().fill(MemoInk.chip))
    }

    private func detail(_ record: ThoughtRecord) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(verbatim: "\(Self.date(record.startedAt)) · \(ThoughtRecord.clock(record.duration))")
                    .font(.caption).foregroundStyle(MemoInk.tertiary).monospacedDigit()
                    .help(record.engine.map { ThoughtEngine.title($0) } ?? "")
                if record.isMeeting { meetingBadge }
                if record.status != .done || center.processing.contains(record.id) { statusChip(record) }
                Spacer(minLength: 0)
            }
            if center.canPlay(record) { playback(record) }
            if let problem = record.recordingProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(MemoInk.warning)
            }
            if record.saveError != nil {
                Label(ThoughtCenter.unsavedNotice(record), systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(MemoInk.warning)
            }
            if record.organized == nil, let missing = ThoughtPipeline.missingNote(record) {
                Label(missing, systemImage: "info.circle").font(.caption).foregroundStyle(MemoInk.tertiary)
            }
            if center.processing.contains(record.id) || record.status.isWorking {
                HStack(spacing: DarvisSpace.compact.value) {
                    ProgressView().controlSize(.small)
                    Text(record.status == .organizing ? "메모로 정리하는 중…" : progressText(record)).font(.callout).foregroundStyle(MemoInk.secondary)
                }
            } else if record.status.isFailed || record.error != nil && record.status != .done {
                failure(record)
            }
            if let organized = record.organized {
                if record.isMeeting { meetingNotes(organized) } else { organizedView(organized) }
            }
            if record.isMeeting {
                let savedCards = center.copilotCards(for: record.id)
                if !savedCards.isEmpty {
                    VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                        section("회의 중 어시스턴트 (\(savedCards.count))")
                        ForEach(savedCards) { card in
                            copilotCardRow(card, recordID: record.id)
                        }
                    }
                }
            }
            if let transcript = record.transcript, !transcript.isEmpty {
                DisclosureGroup(isExpanded: $transcriptExpanded) {
                    Group {
                        if ThoughtTimedTranscript.hasWords(record) {
                            timedTranscript(record)
                        } else {
                            Text(verbatim: transcript).font(.callout).foregroundStyle(MemoInk.secondary).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).darvisPadding(.top, .compact)
                } label: {
                    Text("받아쓴 글").font(.callout.weight(.medium)).foregroundStyle(MemoInk.secondary)
                }
                .tint(MemoInk.secondary)
            }
            footer(record)
        }
        .darvisPadding(.bottom, .regular)
    }

    private func playback(_ record: ThoughtRecord) -> some View {
        let player = center.player(for: record)
        let total = player?.total ?? center.durations(record).reduce(0, +)
        let playing = player?.isPlaying == true
        return HStack(spacing: DarvisSpace.compact.value) {
            Button {
                center.togglePlay(record)
                transcriptExpanded = true
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.body.weight(.semibold))
                    .frame(width: 32, height: 32).background(Circle().fill(MemoInk.chip))
                    .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum).contentShape(Rectangle())
            }
            .buttonStyle(.darvisPress)
            .accessibilityLabel(playing ? "일시 정지" : "녹음 듣기")
            Text(verbatim: "\(ThoughtRecord.clock(player?.time ?? 0)) / \(ThoughtRecord.clock(total))")
                .font(.caption).foregroundStyle(MemoInk.secondary).monospacedDigit()
            if let problem = player?.problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(MemoInk.warning).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func timedTranscript(_ record: ThoughtRecord) -> some View {
        let player = center.player(for: record)
        let timeline = player?.timeline ?? ThoughtTimeline(record: record, durations: center.durations(record))
        return ThoughtTimedTranscript(record: record, timeline: timeline, highlighted: player?.currentIndex,
                                      ink: MemoInk.secondary, accent: DarvisTheme.accent(for: .dark))
            .equatable()
            .environment(\.openURL, OpenURLAction { url in
                guard let index = ThoughtTimedTranscript.index(of: url, in: timeline) else { return .discarded }
                center.seek(record, to: timeline.start(of: index))
                return .handled
            })
    }

    private func progressText(_ record: ThoughtRecord) -> String {
        let done = record.segmentTexts.filter { $0 != nil }.count
        return record.segments.isEmpty ? "받아쓰는 중…" : "받아쓰는 중… \(done)/\(record.segments.count)"
    }

    private func failure(_ record: ThoughtRecord) -> some View {
        let canOrganize = record.transcript != nil
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Label(record.error ?? record.status.title, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(MemoInk.warning)
            Button {
                if canOrganize { center.reorganize(record.id) } else { center.process(record.id) }
            } label: {
                Text(canOrganize ? "다시 정리" : record.status == .interrupted ? "남은 소리로 정리" : "다시 시도")
                    .font(.callout.weight(.medium))
                    .darvisPadding(.horizontal, .roomy).frame(minHeight: 32)
                    .background(Capsule().fill(MemoInk.chip))
                    .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
            }
            .buttonStyle(.darvisPress)
            .disabled(record.status == .interrupted && record.segments.isEmpty)
        }
    }

    @ViewBuilder private func organizedView(_ organized: ThoughtOrganized) -> some View {
        if !organized.memos.isEmpty {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                HStack {
                    section("메모 \(organized.memos.count)개")
                    Spacer()
                    Button("모두 복사") { center.copyAll(organized) }
                        .buttonStyle(.darvisLink(small: true, tall: true, tint: MemoInk.secondary))
                }
                ForEach(organized.memos) { memo in memoCard(memo) }
            }
        }
        if !organized.echo.isEmpty {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                section("내 생각 정리")
                Text(verbatim: organized.echo).font(.callout).foregroundStyle(MemoInk.secondary)
                    .lineLimit(echoExpanded ? nil : 6).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if organized.echo.count > 240 {
                    Button(echoExpanded ? "접기" : "더 보기") { echoExpanded.toggle() }
                        .buttonStyle(.darvisLink(small: true, tint: MemoInk.tertiary))
                }
            }
        }
        if !organized.openQuestions.isEmpty { bullets("열린 질문", organized.openQuestions, symbol: "questionmark.circle") }
        if !organized.nextActions.isEmpty { bullets("다음 행동 후보", organized.nextActions, symbol: "circle") }
        ForEach(organized.notes, id: \.self) { note in
            Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(MemoInk.tertiary)
        }
    }

    @ViewBuilder private func meetingNotes(_ organized: ThoughtOrganized) -> some View {
        if !organized.echo.isEmpty {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                section("요약")
                Text(verbatim: organized.echo).font(.callout).foregroundStyle(MemoInk.secondary)
                    .lineLimit(echoExpanded ? nil : 8).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if organized.echo.count > 320 {
                    Button(echoExpanded ? "접기" : "더 보기") { echoExpanded.toggle() }
                        .buttonStyle(.darvisLink(small: true, tint: MemoInk.tertiary))
                }
            }
        }
        if !organized.memos.isEmpty {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                HStack {
                    section("결정·요점 \(organized.memos.count)개")
                    Spacer()
                    Button("모두 복사") { center.copyAll(organized) }
                        .buttonStyle(.darvisLink(small: true, tall: true, tint: MemoInk.secondary))
                }
                ForEach(organized.memos) { memo in memoCard(memo) }
            }
        }
        if !organized.openQuestions.isEmpty { bullets("열린 질문", organized.openQuestions, symbol: "questionmark.circle") }
        if !organized.nextActions.isEmpty { bullets("할 일", organized.nextActions, symbol: "circle") }
        ForEach(organized.notes, id: \.self) { note in
            Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(MemoInk.tertiary)
        }
    }

    private func memoCard(_ memo: ThoughtMemo) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Text(verbatim: memo.title).font(.callout.weight(.medium)).lineLimit(2)
                Spacer(minLength: 4)
                Text(verbatim: memo.tag).font(.callout.weight(.medium)).foregroundStyle(MemoInk.secondary)
                    .darvisPadding(.horizontal, .compact).frame(height: 20).background(Capsule().fill(MemoInk.chip))
                Button { center.copy(memo) } label: {
                    Image(systemName: "doc.on.doc").font(.caption).foregroundStyle(MemoInk.secondary)
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.darvisPress).accessibilityLabel("복사: \(memo.title)").help("제목과 내용을 복사")
            }
            Text(verbatim: memo.body).font(.callout).foregroundStyle(MemoInk.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .darvisPadding(.regular)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(MemoInk.card))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(MemoInk.edge))
    }

    private func bullets(_ title: String, _ items: [String], symbol: String) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            section(title)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Label { Text(verbatim: item).font(.callout).foregroundStyle(MemoInk.secondary) } icon: {
                    Image(systemName: symbol).font(.caption).foregroundStyle(MemoInk.tertiary)
                }
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.callout.weight(.medium)).foregroundStyle(MemoInk.primary)
    }

    private func footer(_ record: ThoughtRecord) -> some View {
        HStack(spacing: DarvisSpace.regular.value) {
            if record.status == .done, record.transcript != nil {
                Button("다시 정리") { center.reorganize(record.id) }
                    .buttonStyle(.darvisLink(tall: true, tint: MemoInk.secondary))
                    .disabled(center.processing.contains(record.id))
            }
            Spacer(minLength: 0)
            if confirmDelete == record.id {
                Text("휴지통으로 옮길까요?").font(.caption).foregroundStyle(MemoInk.secondary)
                Button("취소") { confirmDelete = nil }
                    .buttonStyle(.darvisLink(tall: true, tint: MemoInk.secondary))
                Button("삭제") { confirmDelete = nil; center.delete(record.id) }
                    .buttonStyle(.darvisLink(tall: true, tint: MemoInk.red))
            } else {
                Button("삭제") { confirmDelete = record.id }
                    .buttonStyle(.darvisLink(tall: true, tint: MemoInk.tertiary))
                    .disabled(center.processing.contains(record.id))
            }
        }
        .font(.callout)
    }

    static func summary(_ record: ThoughtRecord) -> String {
        if let title = record.organized?.memos.first?.title { return title }
        if let echo = record.organized?.echo, !echo.isEmpty { return String(echo.prefix(60)) }
        if let transcript = record.transcript, !transcript.isEmpty { return String(transcript.prefix(60)) }
        return record.isMeeting ? "회의 녹음" : "생각 녹음"
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M월 d일 a h:mm"
        return formatter
    }()
    static func date(_ date: Date) -> String { formatter.string(from: date) }
}
