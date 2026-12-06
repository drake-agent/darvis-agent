import Foundation
import OSLog
import DarvisCore

public enum DictationTarget: Equatable, Sendable { case frontApp }

public enum DictationPhase: Equatable, Sendable { case waiting, capturing, finishing }

public enum VoiceState: Equatable, Sendable {
    case idle, preparing, listening, finishing, speaking, recordingThought
    case dictating(DictationPhase)
}

package enum VoiceOutputOwner: Equatable, Sendable { case idle, speaking, recordingThought }

extension DarvisViewModel {
    public var voiceState: VoiceState {
        if dictationTarget != nil {
            switch talk {
            case .listening: return .dictating(.capturing)
            case .finishing, .attachingPictures: return .dictating(.finishing)
            case .idle, .armed, .preparing: return .dictating(.waiting)
            }
        }
        switch talk {
        case .preparing: return .preparing
        case .listening: return .listening
        case .finishing, .attachingPictures: return .finishing
        case .idle, .armed:
            switch voiceOutput {
            case .idle: return .idle
            case .speaking: return .speaking
            case .recordingThought: return .recordingThought
            }
        }
    }

    public var isListening: Bool {
        get { talk.isListening }
        set { if newValue { talk = .listening(heard: nil) } else if talk.isListening { talk = .idle } }
    }

    public internal(set) var isDictating: Bool {
        get { dictationTarget != nil }
        set { dictationTarget = newValue ? (dictationTarget ?? .frontApp) : nil }
    }

    public internal(set) var isSpeaking: Bool {
        get { voiceOutput == .speaking }
        set {
            if newValue { if voiceOutput == .idle { voiceOutput = .speaking } }
            else if voiceOutput == .speaking { voiceOutput = .idle }
        }
    }

    var isTalkQuiet: Bool { !isListening && !isPreparingSpeech && !isFinishingSpeech }

    public var isRecordingThought: Bool {
        get { voiceOutput == .recordingThought }
        set {
            if newValue {
                guard voiceOutput != .recordingThought else { return }
                voiceOutput = .recordingThought
                stopSpeaking()
            } else if voiceOutput == .recordingThought {
                voiceOutput = .idle
                scheduleDeferredNotices()
            }
        }
    }

    func withdrawAcknowledgement(_ requestID: UUID) {
        acknowledgements.removeValue(forKey: requestID)?.cancel()
        if let line = acknowledgementLines.removeValue(forKey: requestID) { _ = speechOutput?.withdraw(line) }
        acknowledgementLineIDs = acknowledgementLineIDs.filter { $0.value != requestID }
    }

    func limitsSpeech(_ record: TaskRecord) -> Bool {
        speaksOpeningOnly && !SpokenOpening.asksToReadAloud(record.prompt)
    }

    private func speakAnswerSentence(_ sentence: String, record: TaskRecord) {
        answerStarted.insert(record.requestID)
        withdrawAcknowledgement(record.requestID)
        if limitsSpeech(record) {
            var opening = openings[record.id] ?? SpokenOpening()
            let now = opening.admit(sentence)
            openings[record.id] = opening
            guard now else { return }
        }
        enqueue(sentence, answer: record.id)
    }

    func scheduleAcknowledgement(_ requestID: UUID, category: Acknowledgement.Category, english: Bool, agent: String) {
        guard speechOutput != nil, !isDemo else { return }
        let started = Date(), delay = acknowledgementDelay
        acknowledgements.removeValue(forKey: requestID)?.cancel()
        acknowledgements[requestID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.acknowledgements.removeValue(forKey: requestID)
            let direct = self.tasks.first(where: { $0.requestID == requestID })?.activity == ToolActivity.directAnswer
            guard self.voiceRequestIDs.contains(requestID), self.voiceRepliesEnabled, self.callResultToRealtime == nil,
                  !self.isListening, !self.talk.isPending, !direct,
                  !self.isRecordingThought,
                  Acknowledgement.shouldSpeak(elapsed: Date().timeIntervalSince(started) + 0.001,
                                              answerStarted: self.answerStarted.contains(requestID), after: delay) else { return }
            let line = Acknowledgement.choose(category, english: english, agent: agent, avoiding: self.lastAcknowledgement)
            self.lastAcknowledgement = line
            let spoken = SpokenLine(line)
            let wasSpeaking = self.isSpeaking
            self.acknowledgementLineIDs[spoken.id] = requestID
            if self.speechOutput?.enqueue(line: spoken) == true {
                if self.speechOutput?.reportsLineStarts == false, !wasSpeaking {
                    self.acknowledgementLineIDs.removeValue(forKey: spoken.id)
                    self.voiceTiming.noteSound(requestID, answer: false)
                    self.onLineAudible?()
                }
                self.noteSpoken(line)
                self.acknowledgementLines[requestID] = line
                self.spokenSentences.send(line)
            } else {
                self.acknowledgementLineIDs.removeValue(forKey: spoken.id)
            }
        }
    }

    static let silencedReply = Int.max

    func observeConversationSpeech(_ record: TaskRecord) {
        if spokenPrefix[record.id] == Self.silencedReply {
            if record.status.isTerminal {
                voiceRequestIDs.remove(record.requestID)
                withdrawAcknowledgement(record.requestID)
                spokenPrefix.removeValue(forKey: record.id); spokenSource.removeValue(forKey: record.id)
                openings.removeValue(forKey: record.id); answerStarted.remove(record.requestID)
                settleMute()
            }
            return
        }
        if let result = record.result, let prefix = spokenSource[record.id], !result.hasPrefix(prefix) {
            spokenPrefix.removeValue(forKey: record.id)
            spokenSource.removeValue(forKey: record.id)
            openings.removeValue(forKey: record.id)
        }
        let count = spokenPrefix[record.id] ?? 0
        if !record.status.isTerminal {
            guard let result = record.result, !result.isEmpty, result.count >= count else { return }
            if SpokenReply.holdsSecret(result) {
                answerStarted.insert(record.requestID)
                withdrawAcknowledgement(record.requestID)
                enqueue(SpokenReply.secretNotice, answer: record.id)
                spokenPrefix[record.id] = Self.silencedReply
                return
            }
            let characters = Array(result.dropFirst(count))
            var start = 0, consumed = 0
            for index in characters.indices {
                let character = characters[index]
                let boundary = character == "\n" || (".!?。！؟？".contains(character)
                    && (index + 1 == characters.count || characters[index + 1].isWhitespace))
                guard boundary else { continue }
                let sentence = SpokenReply.plainText(String(characters[start...index]))
                if !sentence.isEmpty { speakAnswerSentence(sentence, record: record) }
                consumed = index + 1
                start = consumed
            }
            if consumed > 0 {
                spokenPrefix[record.id] = count + consumed
                spokenSource[record.id] = String(result.prefix(count + consumed))
            }
            return
        }
        voiceRequestIDs.remove(record.requestID)
        withdrawAcknowledgement(record.requestID)
        defer {
            spokenPrefix.removeValue(forKey: record.id); spokenSource.removeValue(forKey: record.id)
            openings.removeValue(forKey: record.id); answerStarted.remove(record.requestID)
        }
        if record.status == .completed, let result = record.result, SpokenReply.holdsSecret(result) {
            enqueue(SpokenReply.secretNotice, answer: record.id)
        } else if record.status == .completed, let result = record.result {
            let rest = String(result.dropFirst(count))
            let tail: String
            if limitsSpeech(record) {
                var opening = openings[record.id] ?? SpokenOpening()
                tail = opening.finish(remaining: SpokenOpening.sentences(in: rest)).joined(separator: " ")
            } else { tail = SpokenReply.plainText(rest) }
            if !tail.isEmpty { enqueue(tail, answer: record.id) }
        } else if count == 0, let text = SpokenReply.text(for: record) { speakReply(text, answer: record.id) }
        else if record.status == .failed, let text = SpokenReply.text(for: record) {
            enqueue(text, answer: record.id)
        }
        settleMute()
    }

    func speakReply(_ text: String, answer: UUID? = nil) {
        guard let speechOutput, !isRecordingThought, callResultToRealtime == nil else { return }
        let key = answer ?? UUID()
        record(text, answer: key, fresh: true)
        let line = SpokenLine(text, answer: key)
        queuedLines = [line]
        if speechOutput.speak(line: line) {
            if !speechOutput.reportsLineStarts { lineStarted(line.id) }
            spokenSentences.send(text)
        } else {
            queuedLines.removeAll()
            errorMessage = "한국어 음성 재생 실패 · 답은 화면에"
        }
    }

    @discardableResult func enqueue(_ text: String, answer key: UUID) -> Bool {
        guard let speechOutput, !isRecordingThought, callResultToRealtime == nil else { return false }
        let wasSpeaking = isSpeaking
        let line = SpokenLine(text, answer: key)
        queuedLines.append(line)
        if queuedLines.count > 64 { queuedLines.removeFirst() }
        guard speechOutput.enqueue(line: line) else {
            queuedLines.removeAll { $0.id == line.id }
            return false
        }
        record(text, answer: key, fresh: false)
        if !speechOutput.reportsLineStarts, !wasSpeaking { lineStarted(line.id) }
        spokenSentences.send(text)
        return true
    }

    func record(_ text: String, answer key: UUID, fresh: Bool) {
        noteSpoken(text)
        if let index = spokenAnswers.firstIndex(where: { $0.key == key }) {
            var entry = spokenAnswers.remove(at: index)
            entry.lines = fresh ? [text] : entry.lines + [text]
            spokenAnswers.append(entry)
        } else {
            spokenAnswers.append((key, [text]))
            if spokenAnswers.count > 8 { evictSpokenAnswer() }
        }
    }

    private func evictSpokenAnswer() {
        let pending = Set(queuedLines.map(\.answer)).union(playingAnswer.map { [$0] } ?? [])
        while spokenAnswers.count > 8,
              let index = spokenAnswers.dropLast().firstIndex(where: { !pending.contains($0.key) }) {
            spokenAnswers.remove(at: index)
        }
        if spokenAnswers.count > 8 + 64 { spokenAnswers.removeFirst() }
    }

    func lineStarted(_ id: UUID) {
        guard let index = queuedLines.firstIndex(where: { $0.id == id }) else { return }
        let key = queuedLines[index].answer
        onLineAudible?()
        if let requestID = tasks.first(where: { $0.id == key })?.requestID { voiceTiming.noteSound(requestID, answer: true) }
        noteSpoken(queuedLines[index].text)
        let text = queuedLines[index].text
        if let now = spokenNow, now.answer == key, Date().timeIntervalSince(now.startedAt) < 0.15 {
            spokenNow = SpokenNow(text: now.text + " " + text, answer: key, startedAt: now.startedAt)
        } else {
            spokenNow = SpokenNow(text: text, answer: key)
        }
        queuedLines.removeFirst(index + 1)
        playingAnswer = key
        canMuteSpeech = isSpeaking && speechOutput?.supportsMute == true
        if isSpeechMuted, mutedAnswer != key { setSpeechMuted(false) }
        else if isSpeechMuted, !canMuteSpeech { setSpeechMuted(false) }
    }

    func settleMute() {
        guard isSpeechMuted, !isSpeaking else { return }
        if let key = mutedAnswer {
            if queuedLines.contains(where: { $0.answer == key }) { return }
            if let task = tasks.first(where: { $0.id == key }), !task.status.isTerminal { return }
        }
        setSpeechMuted(false)
    }

    public func stopSpeaking() {
        heldAnswers.removeAll()
        queuedLines.removeAll()
        deferredNotices.removeAll()
        voiceRequestIDs.removeAll()
        voiceTiming.endAll(.cancelled)
        spokenPrefix.removeAll()
        spokenSource.removeAll()
        openings.removeAll()
        answerStarted.removeAll()
        stopPlayback()
    }

    func stopPlayback() {
        acknowledgements.values.forEach { $0.cancel() }
        acknowledgements.removeAll()
        acknowledgementLines.removeAll()
        acknowledgementLineIDs.removeAll()
        speechOutput?.stop()
        duckedBargeIn = nil
        speechOutput?.setDucked(false)
        isSpeaking = false
        spokenNow = nil
        setSpeechMuted(false)
    }

    public func toggleSpeechMute() {
        if isSpeechMuted { setSpeechMuted(false); return }
        guard isSpeaking, canMuteSpeech, playingAnswer != nil else { return }
        setSpeechMuted(true)
    }

    func setSpeechMuted(_ muted: Bool) {
        mutedAnswer = muted ? playingAnswer : nil
        guard muted != isSpeechMuted else { return }
        isSpeechMuted = muted
        speechOutput?.setMuted(muted)
    }

    public func replayLastAnswer() {
        guard let speechOutput, !isDemo, !isListening, !talk.isPending, !isRecordingThought,
              let key = playingAnswer ?? spokenAnswers.last?.key,
              let lines = spokenAnswers.first(where: { $0.key == key })?.lines, !lines.isEmpty else { return }
        let text = lines.joined(separator: " ")
        let waiting = queuedLines.filter { $0.answer != key }
        setSpeechMuted(false)
        let line = SpokenLine(text, answer: key)
        queuedLines = [line]
        guard speechOutput.speak(line: line) else {
            queuedLines.removeAll()
            errorMessage = "한국어 음성 재생 실패 · 답은 화면에"
            return
        }
        if !speechOutput.reportsLineStarts { lineStarted(line.id) }
        spokenSentences.send(text)
        for line in waiting {
            queuedLines.append(line)
            if !speechOutput.enqueue(line: line) { queuedLines.removeLast() }
        }
    }

    public func previewVoiceReply(language: String = "ko-KR") {
        guard voiceRepliesEnabled, !isDemo, !isListening, !talk.isPending else { return }
        speakReply(language == "en-US" ? "From now on, I'll read your results aloud. Press the microphone again to stop."
                   : "이제 말로 요청하시면 결과를 음성으로 알려드릴게요. 마이크를 다시 누르면 읽기를 멈춥니다.")
    }

    func resetVoiceReplies() {
        stopSpeaking()
        codingPrompt.silenceReply()
    }

    func noteVoiceText(_ record: TaskRecord) {
        guard voiceTiming.contains(record.requestID) else { return }
        if record.result?.isEmpty == false { voiceTiming.noteText(record.requestID) }
        switch record.status {
        case .completed: voiceTiming.noteFinished(record.requestID, .succeeded)
        case .failed: voiceTiming.noteFinished(record.requestID, .failed)
        case .cancelled: voiceTiming.end(record.requestID, .cancelled)
        default: if record.status.isTerminal { voiceTiming.end(record.requestID, .abandoned) }
        }
    }

    public func speakNotice(_ line: String) { speakNotice(line, answer: nil) }

    package func speakNotice(_ line: String, answer: UUID?, call: Bool = false) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard voiceRepliesEnabled || (call && phoneCallOpen), !text.isEmpty, callResultToRealtime == nil else { return }
        let key = answer ?? UUID()
        if isListening || isRecordingThought {
            deferredNotices.append(DeferredNotice(text: text, answer: key, call: call))
            if deferredNotices.lazy.filter({ !$0.call }).count > 8,
               let plain = deferredNotices.firstIndex(where: { !$0.call }) {
                deferredNotices.remove(at: plain)
            }
            return
        }
        enqueue(text, answer: key)
    }

    package var deferredNoticeTexts: [String] { deferredNotices.map(\.text) }

    func scheduleDeferredNotices() {
        guard !deferredNotices.isEmpty else { return }
        Task { @MainActor [weak self] in self?.flushDeferredNotices() }
    }

    package static let deferredCallOpeningsSpoken = 3

    private func flushDeferredNotices() {
        guard !isListening, !isRecordingThought, !deferredNotices.isEmpty else { return }
        let waiting = deferredNotices
        deferredNotices.removeAll()
        guard voiceRepliesEnabled else { return }
        let calls = waiting.lazy.filter(\.call).count
        let unsaid = max(0, calls - Self.deferredCallOpeningsSpoken)
        var callsSeen = 0
        for notice in waiting {
            if notice.call {
                callsSeen += 1
                if callsSeen == Self.deferredCallOpeningsSpoken + 1 {
                    let more = "결과 \(unsaid)개가 더 있어요. 화면에서 확인해 주세요." // copy:voice
                    enqueue(more, answer: UUID())
                }
                if callsSeen > Self.deferredCallOpeningsSpoken { continue }
            }
            enqueue(notice.text, answer: notice.answer)
        }
    }

    public var voiceStatus: String {
        if let pointingNotice, isListening || isFinishingSpeech { return pointingNotice }
        if isPreparingSpeech { return "마이크 준비 중 · 놓으면 취소" }
        if talk.heard != nil { return "인식 완료 · 놓으면 보냄" }
        if isListening, !pointingThumbnails.isEmpty { return "\(pointingThumbnails.count)곳 가리킴 · 놓으면 함께 전달" }
        if isListening, isDictating { return "받아쓰는 중 · 놓으면 지금 칸에 입력" }
        if isListening { return answerSpeechTarget == nil ? "듣는 중 · 놓으면 보냄" : "답 듣는 중 · 놓으면 글로 남김" }
        if isFinishingSpeech { return "음성 정리 중 · 마이크 꺼짐" }
        return "마이크 꺼짐 · 누른 채 말하기"
    }

    public func beginPushToTalk() {
        beginSpeech(answerTarget: nil, onAnswerText: nil)
    }

    public func armMicrophone() {
        guard reachesMac, !isBusy, !talk.isActive, !showCodexPrompt, !showWorkPlan, !isRecordingThought, !isRedlining else { return }
        talk = .armed
        claimMicrophone()
        speech.lockOnDevice(false)
        speech.startEarly()
        trace("microphone armed")
    }

    public func disarmMicrophone() {
        guard case .armed = talk else { return }
        talk = .idle
        speech.discardEarlyStart()
        releaseMicrophone()
        trace("microphone disarmed: hold cancelled, nothing kept")
    }

    public func beginPushToTalk(pointing session: PointingSession?, talkKey: Bool = false, dictate: Bool = false) {
        if case .armed = talk { talk = .idle }
        beginSpeech(answerTarget: nil, onAnswerText: nil, dictate: dictate)
        if talkKey, isPreparingSpeech || isListening { talkKeyHeld = true }
        if !(isPreparingSpeech || isListening) { speech.discardEarlyStart(); releaseMicrophone() }
        guard let session else { return }
        guard isPreparingSpeech || isListening else { session.cancel(); return }
        pointing = session
    }

    public func addPointingThumbnail(_ attachment: PointingAttachment) {
        let saving: Bool
        switch talk {
        case .preparing, .listening, .finishing: saving = pointing != nil
        case .attachingPictures: saving = true
        case .idle, .armed: saving = false
        }
        guard saving, !pointingThumbnails.contains(where: { $0.number == attachment.number }) else { return }
        pointingThumbnails.append(attachment)
    }

    package func replaceSpeechInputForVerification(_ input: any SpeechInput) {
        stopListening()
        speech = input
    }

    package func previewPointing(_ attachments: [PointingAttachment]) { pointingThumbnails = attachments }

    public func showPointingNotice(_ text: String) {
        showTimed(text, in: \.pointingNotice, clearedBy: \.noticeClear, after: .seconds(4))
    }

    package func beginAnswerPushToTalk(_ target: QuestionSpeechTarget, onText: @escaping (String) -> Void) {
        guard isConnected, canAnswerQuestion(target) else {
            errorMessage = "지금 답할 질문 없음 · 연결과 질문 상태 확인"
            return
        }
        beginSpeech(answerTarget: target, onAnswerText: onText)
    }

    func canAnswerQuestion(_ target: QuestionSpeechTarget) -> Bool {
        guard let task = tasks.first(where: { $0.id == target.taskID }), task.status == .awaitingInput,
              let input = task.pendingInput, input.id == target.inputID, input.expiresAt > Date() else { return false }
        return input.questions.contains { $0.id == target.questionID }
    }

    private func beginSpeech(answerTarget: QuestionSpeechTarget?, onAnswerText: ((String) -> Void)?, dictate: Bool = false) {
        stopPlayback()
        guard !isDemo else { errorMessage = "미리보기 중 음성 입력 꺼짐 · 미리보기 종료 필요"; return }
        guard !isBusy, !talk.isListening, !talk.isPending else { return }
        guard !showCodexPrompt, !showWorkPlan else { return }
        guard !isRecordingThought else { trace("talk hold ignored: thought recording"); return }
        guard !isRedlining else { trace("talk hold ignored: redline"); return }
        if answerTarget == nil, !dictate, let id = followUpTaskID, let reason = followUpUnavailableReason(id) {
            errorMessage = reason; return
        }
        speechGeneration += 1
        let generation = speechGeneration
        trace("begin #\(generation) speaking was \(isSpeaking)")
        let timingID = UUID()
        speechPreparationTiming = CommandTiming.shared.begin(.speechPreparation, requestID: timingID)
        errorMessage = nil
        speechText = ""
        clearLiveDictation()
        answerSpeechTarget = answerTarget
        dictationTarget = dictate && answerTarget == nil ? .frontApp : nil
        speech.lockOnDevice(dictationTarget != nil)
        draftBeforeSpeech = draft
        talk = .preparing(heard: nil)
        busy = .speech
        claimMicrophone()
        speech.onText = { [weak self] text in
            guard let self, generation == self.speechGeneration else { return }
            if let answerTarget, !self.canAnswerQuestion(answerTarget) || !self.isConnected {
                self.stopListening()
                return
            }
            self.speechText = SecretText.scrub(text)
            if self.dictationTarget != nil, self.talk.isListening || self.talk.isPreparing {
                self.liveDictation = .live(text)
            }
        }
        speech.onFinish = { [weak self] text, error in
            guard let self, generation == self.speechGeneration else {
                self?.trace("transcript for #\(generation) arrived after it was stopped")
                return
            }
            if case .attachingPictures = self.talk { self.trace("second transcript for #\(generation) dropped"); return }
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let released = self.talk.isFinishing
            self.trace("transcript #\(generation): \(text.count) chars, error \(error != nil), released \(released), draft changed \(self.draft != self.draftBeforeSpeech)")
            if let summary = self.speech.captureSummary() { self.trace("audio #\(generation): \(summary)") }
            self.speechFinalizationTiming?.finish(error == nil && !text.isEmpty ? .succeeded : .failed)
            if let answerTarget {
                let valid = self.isConnected && self.canAnswerQuestion(answerTarget)
                self.stopListening()
                guard valid else {
                    self.errorMessage = "음성 답변 취소됨 · 질문 닫힘 또는 끊김"
                    return
                }
                if !text.isEmpty { onAnswerText?(text) }
                if let error { self.errorMessage = error }
                else if text.isEmpty { self.errorMessage = "말소리 인식 실패 · 다시 누른 채 말하기" }
                return
            }
            if !released && error == nil && !text.isEmpty {
                self.talk = self.talk.isPreparing ? .preparing(heard: text) : .listening(heard: text)
                self.speechText = SecretText.scrub(text)
                return
            }
            if let route = self.dictationTarget {
                let shown = self.liveDictation
                self.stopListening()
                if let error { self.errorMessage = error }
                else if text.isEmpty { self.errorMessage = "말소리 인식 실패 · 다시 누른 채 말하기" }
                else if released {
                    self.trace("dictation #\(generation): \(text.count) chars")
                    self.showFinalDictation(text, over: shown)
                    switch route { case .frontApp: self.onDictation?(text) }
                }
                return
            }
            let shouldSubmit = released && error == nil && !text.isEmpty
                && self.draft == self.draftBeforeSpeech
            if shouldSubmit, let pointing = self.pointing {
                self.pointing = nil
                self.talk = .attachingPictures(pointing)
                Task { [weak self] in
                    let outcome = await pointing.finish(transcript: text)
                    guard let self, generation == self.speechGeneration else {
                        self?.trace("pictures for #\(generation) ready after it was stopped; dropped")
                        pointing.cancel(); return
                    }
                    self.trace("pictures for #\(generation): \(outcome.attachments.count)")
                    self.talk = .finishing
                    self.stopListening()
                    if self.offerPRLine(outcome, words: text) { return }
                    self.draft = self.draft.isEmpty ? outcome.text : self.draft + " " + outcome.text
                    self.pendingAttachments = outcome.attachments
                    if let notice = outcome.notice { self.showPointingNotice(notice) }
                    self.send(timingID: timingID, usesVoice: true)
                }
                return
            }
            self.stopListening()
            if !text.isEmpty {
                self.draft = self.draft.isEmpty ? text : self.draft + " " + text
            }
            if let error { self.errorMessage = error }
            else if text.isEmpty { self.errorMessage = "말소리 인식 실패 · 다시 누른 채 말하기" }
            else if shouldSubmit { self.send(timingID: timingID, usesVoice: true) }
            else { self.errorMessage = "인식한 말 입력창에 남김 · 확인 후 보내기" }
        }
        Task { [weak self] in
            guard let self, generation == self.speechGeneration, self.isPreparingSpeech else { return }
            do {
                try await self.speech.start()
                guard generation == self.speechGeneration else { return }
                let heard = self.talk.heard
                let capturing = self.speech.isCapturing || heard != nil
                self.trace("listening #\(generation): \(capturing)")
                PhoneHaptics.play(capturing ? .listenStart : .listenFailed)
                self.speechPreparationTiming?.finish(capturing ? .succeeded : .failed)
                guard capturing else { self.stopListening(); return }
                self.talk = .listening(heard: heard)
            } catch {
                guard generation == self.speechGeneration else { return }
                self.speechPreparationTiming?.finish(error is CancellationError ? .cancelled : .failed)
                if !(error is CancellationError) { PhoneHaptics.play(.listenFailed) }
                self.stopListening()
                self.errorMessage = error.localizedDescription
                return
            }
            self.release(.speech)
        }
    }

    public func endPushToTalk() {
        guard answerSpeechTarget == nil else { return }
        talkKeyHeld = false
        trace("release #\(speechGeneration): listening \(isListening) preparing \(isPreparingSpeech) finishing \(isFinishingSpeech)")
        pointing?.release()
        finishSpeech()
    }

    package func endAnswerPushToTalk(_ target: QuestionSpeechTarget) {
        guard answerSpeechTarget == target else { return }
        finishSpeech()
    }

    package func stopAnswerSpeech(_ target: QuestionSpeechTarget) {
        if answerSpeechTarget == target { stopListening() }
    }

    private func finishSpeech() {
        if talk.isPreparing { stopListening(); return }
        guard case .listening(let heard) = talk else { return }
        PhoneHaptics.play(.listenEnd)
        if isDictating { liveDictation = liveDictation?.locked() }
        talk = .finishing
        busy = .speech
        if let requestID = speechPreparationTiming?.requestID {
            speechFinalizationTiming = CommandTiming.shared.begin(.speechFinalization, requestID: requestID)
            speechRelease = (requestID, .now)
        }
        if let heard { speech.onFinish?(heard, nil) }
        else { speech.stop() }
    }

    public func toggleAccessibleSpeech() {
        guard answerSpeechTarget == nil else { return }
        if isListening { endPushToTalk() }
        else if isPreparingSpeech { stopListening() }
        else { beginPushToTalk() }
    }

    public func appResignedActive(_ reason: String) {
        guard !talkKeyHeld else {
            if isListening || isPreparingSpeech { trace("kept #\(speechGeneration) through \(reason): talk key held") }
            return
        }
        stopListening(reason: reason)
    }

    public func stopListening(reason: String) {
        if talk.isActive { trace("stopped #\(speechGeneration) by \(reason)") }
        stopListening()
    }

    public func stopListening() {
        speechPreparationTiming?.finish(.cancelled)
        speechFinalizationTiming?.finish(.cancelled)
        speechPreparationTiming = nil
        speechFinalizationTiming = nil
        speechGeneration += 1
        speech.cancel()
        talkKeyHeld = false
        let hold = talk
        pointing?.cancel()
        pointing = nil
        if case .attachingPictures(let saving) = hold { saving.cancel() }
        if !pointingThumbnails.isEmpty { pointingThumbnails = [] }
        if hold.isActive { release(.speech) }
        talk = .idle
        speechText = ""
        answerSpeechTarget = nil
        dictationTarget = nil
        clearLiveDictation()
        speech.onText = nil
        speech.onFinish = nil
        releaseMicrophone()
    }

    private func showFinalDictation(_ text: String, over shown: LiveDictationLine?) {
        let final = shown.map { $0.finalized(text) } ?? LiveDictationLine.live(text).locked().finalized(text)
        liveDictation = final
        liveDictationClear = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(LiveDictationLine.highlightSeconds)) } catch { return }
            self?.liveDictation = nil
        }
    }

    private func clearLiveDictation() {
        liveDictationClear?.cancel()
        liveDictationClear = nil
        if liveDictation != nil { liveDictation = nil }
    }

    private func claimMicrophone() {
        #if os(macOS)
        MicrophoneArbiter.shared.claim("talk")
        #endif
    }

    private func releaseMicrophone() {
        #if os(macOS)
        MicrophoneArbiter.shared.release("talk")
        #endif
    }

    private func noteSpoken(_ line: String) {
        let now = Date()
        recentSpokenLines.append((now, line))
        recentSpokenLines.removeAll { now.timeIntervalSince($0.at) > 180 }
        if recentSpokenLines.count > 40 { recentSpokenLines.removeFirst(recentSpokenLines.count - 40) }
    }

    package var lastSpokenQuestion: (text: String, endedAt: Date)? {
        guard let last = recentSpokenLines.last else { return nil }
        let ended = isSpeaking ? Date() : max(last.at, speechEndedAt ?? last.at)
        return (last.text, ended)
    }

    package func spokenWithin(_ seconds: TimeInterval) -> [String] {
        let now = Date()
        return recentSpokenLines.filter { now.timeIntervalSince($0.at) <= seconds }.map { $0.text }
    }

    package func spoken(from start: Date, to end: Date) -> [String] {
        var seen = Set<String>()
        return recentSpokenLines.filter { $0.at <= end && $0.at >= start.addingTimeInterval(-30) }
            .map { $0.text }.filter { seen.insert($0).inserted }
    }
}
