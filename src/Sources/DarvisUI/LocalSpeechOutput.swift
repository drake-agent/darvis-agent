import AVFoundation
import DarvisCore
import OSLog

package struct SpokenLine: Equatable, Sendable {
    package let id: UUID
    package let answer: UUID
    package let text: String

    package init(_ text: String, answer: UUID = UUID(), id: UUID = UUID()) {
        self.id = id
        self.answer = answer
        self.text = text
    }

    package static func sameAnswerPrefix(_ lines: [SpokenLine]) -> Int {
        guard let first = lines.first else { return 0 }
        return lines.prefix { $0.answer == first.answer }.count
    }
}

package struct SpokenNow: Equatable, Sendable {
    package let id: UUID
    package let answer: UUID
    package let text: String
    package let rate: Double
    package let startedAt: Date

    package init(text: String, answer: UUID, rate: Double = 1, startedAt: Date = Date(), id: UUID = UUID()) {
        self.id = id; self.answer = answer; self.text = text; self.rate = rate; self.startedAt = startedAt
    }
}

@MainActor
package protocol SpeechOutput: AnyObject {
    var onSpeakingChange: ((Bool) -> Void)? { get set }
    func speak(_ text: String) -> Bool
    func enqueue(_ text: String) -> Bool
    func speak(line: SpokenLine) -> Bool
    func enqueue(line: SpokenLine) -> Bool
    func withdraw(_ text: String) -> Bool
    func stop()
    func setMuted(_ muted: Bool)
    var supportsMute: Bool { get }
    var supportsDuck: Bool { get }
    func setDucked(_ ducked: Bool)
    var onSupportsMuteChange: ((Bool) -> Void)? { get set }
    var reportsLineStarts: Bool { get }
    var onLineStart: ((SpokenLine) -> Void)? { get set }
}

package extension SpeechOutput {
    func enqueue(_ text: String) -> Bool { speak(text) }
    func speak(line: SpokenLine) -> Bool { speak(line.text) }
    func enqueue(line: SpokenLine) -> Bool { enqueue(line.text) }
    func withdraw(_ text: String) -> Bool { false }
    func setMuted(_ muted: Bool) {}
    var supportsMute: Bool { true }
    var supportsDuck: Bool { false }
    func setDucked(_ ducked: Bool) {}
    var onSupportsMuteChange: ((Bool) -> Void)? { get { nil } set {} }
    var reportsLineStarts: Bool { false }
    var onLineStart: ((SpokenLine) -> Void)? { get { nil } set {} }
}

@MainActor
final class LocalSpeechOutput: NSObject, SpeechOutput, AVSpeechSynthesizerDelegate {
    var onSpeakingChange: ((Bool) -> Void)?
    var onLineStart: ((SpokenLine) -> Void)?
    var onSupportsMuteChange: ((Bool) -> Void)?
    var reportsLineStarts: Bool { true }
    private var publishedMute = true
    private let synthesizer = AVSpeechSynthesizer()
    private var utterances: [AVSpeechUtterance] = []
    private var startedUtterances: Set<ObjectIdentifier> = []
    private var lines: [(line: SpokenLine, utterances: [AVSpeechUtterance])] = []
    private var muted = false
    private var avSpeechAnswers: Set<UUID> = []
    private var systemAnswers: Set<UUID> = []
    #if os(macOS)
    private var callPlayer: VoiceAudioPlayer?
    private lazy var callRenderer = CallSpeechRenderer()
    private var callQueue: [SpokenLine] = []
    private var callRendering = false
    private var callGeneration = UUID()
    private var callSpeaking = false
    private var systemVoice: Process?
    private var systemQueue: [(line: SpokenLine, paced: String)] = []
    #else
    private var ownsPlayback = false
    #endif
    private let logger = Logger(subsystem: "app.darvis", category: "VoiceReply")

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String) -> Bool { speak(line: SpokenLine(text)) }

    func enqueue(_ text: String) -> Bool { enqueue(line: SpokenLine(text)) }

    func speak(line: SpokenLine) -> Bool {
        stop()
        return enqueue(line: line)
    }

    func enqueue(line: SpokenLine) -> Bool {
        let text = line.text
        let language = SpokenReply.voiceLanguage(for: text)
        let sentences = SpokenReply.paced(text)
        guard !sentences.isEmpty else { return true }
        #if os(macOS)
        if CallVoiceRouting.active { return enqueueForCall(line) }
        let useSystem = (ReplyVoices.usesSystemVoice(language) || systemAnswers.contains(line.answer))
            && !muted && !avSpeechAnswers.contains(line.answer) && utterances.isEmpty
        if useSystem {
            systemAnswers.insert(line.answer)
            if systemAnswers.count > 16 { systemAnswers.removeFirst() }
            systemQueue.append((line, sentences.joined(separator: " ")))
            if systemVoice == nil { return speakWithSystemVoice() }
            return true
        }
        #endif
        avSpeechAnswers.insert(line.answer)
        if avSpeechAnswers.count > 16 { avSpeechAnswers.removeFirst() }
        var prepared: [AVSpeechUtterance] = []
        for sentence in sentences {
            let runs = SpokenReply.languageRuns(sentence)
            for (index, run) in runs.enumerated() {
                guard let voice = ReplyVoices.voice(for: run.language) else { return false }
                let utterance = AVSpeechUtterance(string: run.text)
                utterance.voice = voice
                utterance.rate = SpokenReply.rate
                utterance.volume = muted ? 0 : 1
                utterance.postUtteranceDelay = index == runs.count - 1 ? SpokenReply.sentencePause : 0
                prepared.append(utterance)
            }
        }
        #if os(iOS)
        guard activatePlayback() else { return false }
        #endif
        onSpeakingChange?(true)
        utterances.append(contentsOf: prepared)
        lines.append((line, prepared))
        if lines.count > 32 { lines.removeFirst() }
        prepared.forEach { synthesizer.speak($0) }
        return true
    }

    func withdraw(_ text: String) -> Bool {
        #if os(macOS)
        if let index = callQueue.firstIndex(where: { $0.text == text }), index > 0 || !callRendering {
            callQueue.remove(at: index)
            return true
        }
        let paced = SpokenReply.paced(text).joined(separator: " ")
        if let index = systemQueue.firstIndex(where: { $0.paced == paced }) { systemQueue.remove(at: index); return true }
        #endif
        guard let index = lines.lastIndex(where: { $0.line.text == text }) else { return false }
        let line = lines[index].utterances.map(ObjectIdentifier.init)
        guard !line.isEmpty, startedUtterances.isEmpty, utterances.contains(where: { line.contains(ObjectIdentifier($0)) }) else { return false }
        lines.remove(at: index)
        let rest = utterances.filter { !line.contains(ObjectIdentifier($0)) }
        utterances.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        let copies = copy(rest)
        guard !copies.isEmpty else {
            #if os(iOS)
            releasePlayback()
            #endif
            onSpeakingChange?(false)
            return true
        }
        utterances = copies
        copies.forEach { synthesizer.speak($0) }
        return true
    }

    private func copy(_ old: [AVSpeechUtterance]) -> [AVSpeechUtterance] {
        old.map { old -> AVSpeechUtterance in
            let copy = AVSpeechUtterance(string: old.speechString)
            copy.voice = old.voice; copy.rate = old.rate; copy.postUtteranceDelay = old.postUtteranceDelay
            copy.volume = muted ? 0 : 1
            for position in lines.indices {
                lines[position].utterances = lines[position].utterances.map { $0 === old ? copy : $0 }
            }
            return copy
        }
    }

    var supportsMute: Bool {
        #if os(macOS)
        return systemVoice == nil
        #else
        return true
        #endif
    }

    private func publishMute() {
        let now = supportsMute
        guard now != publishedMute else { return }
        publishedMute = now
        onSupportsMuteChange?(now)
    }

    var supportsDuck: Bool {
        #if os(macOS)
        return callSpeaking
        #else
        return false
        #endif
    }

    func setDucked(_ ducked: Bool) {
        #if os(macOS)
        callPlayer?.setDucked(ducked)
        #endif
    }

    func setMuted(_ muted: Bool) {
        guard muted != self.muted else { return }
        self.muted = muted
        #if os(macOS)
        callPlayer?.setMuted(muted)
        #endif
        guard !utterances.isEmpty else { return }
        let rest = utterances
        utterances.removeAll()
        startedUtterances.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        utterances = copy(rest)
        utterances.forEach { synthesizer.speak($0) }
    }

    #if os(macOS)
    private func enqueueForCall(_ line: SpokenLine) -> Bool {
        callQueue.append(line)
        if !callSpeaking { callSpeaking = true; onSpeakingChange?(true) }
        pumpCall()
        return true
    }

    private func pumpCall() {
        guard !callRendering, let line = callQueue.first else { return }
        callRendering = true
        let generation = callGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let useSystem: Bool
            if self.systemAnswers.contains(line.answer) {
                useSystem = true
            } else if self.avSpeechAnswers.contains(line.answer) {
                useSystem = false
            } else {
                useSystem = ReplyVoices.usesSystemVoice(SpokenReply.voiceLanguage(for: line.text))
                if useSystem {
                    self.systemAnswers.insert(line.answer)
                    if self.systemAnswers.count > 16 { self.systemAnswers.removeFirst() }
                } else {
                    self.avSpeechAnswers.insert(line.answer)
                    if self.avSpeechAnswers.count > 16 { self.avSpeechAnswers.removeFirst() }
                }
            }
            let pcm = await self.callRenderer.render(line.text, useSystemVoice: useSystem)
            guard generation == self.callGeneration else { return }
            self.callRendering = false
            if self.callQueue.first == line { self.callQueue.removeFirst() }
            let player = self.callPlayer ?? VoiceAudioPlayer(startFrames: 0)
            self.callPlayer = player
            player.setMuted(self.muted)
            if let pcm, !pcm.isEmpty {
                do {
                    try player.enqueue(pcm, onStart: { [weak self] in self?.onLineStart?(line) })
                    self.logger.notice("voiceReply playback=started voice=call")
                } catch {
                    self.logger.error("voiceReply call playback=failed")
                }
            }
            player.finish { [weak self] in self?.callDrained(generation) }
            self.pumpCall()
        }
    }

    private func callDrained(_ generation: UUID) {
        guard generation == callGeneration, callQueue.isEmpty, !callRendering, callSpeaking else { return }
        callSpeaking = false
        logger.notice("voiceReply playback=finished voice=call")
        onSpeakingChange?(false)
    }

    private func stopCall() {
        callGeneration = UUID()
        callQueue.removeAll()
        callRendering = false
        callRenderer.cancel()
        callPlayer?.stop()
        callSpeaking = false
    }

    private func speakWithSystemVoice() -> Bool {
        guard !systemQueue.isEmpty else { onSpeakingChange?(false); return true }
        let count = SpokenLine.sameAnswerPrefix(systemQueue.map(\.line))
        let queued = Array(systemQueue.prefix(count))
        let text = queued.map(\.paced).joined(separator: " ")
        systemQueue.removeFirst(count)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-r", String(SpokenReply.systemWordsPerMinute), "-f", "-"]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.systemVoice === finished else { return }
                self.systemVoice = nil
                _ = self.speakWithSystemVoice()
                self.publishMute()
                self.logger.notice("voiceReply playback=finished voice=system")
            }
        }
        do { try process.run() } catch { systemQueue.removeAll(); onSpeakingChange?(false); return false }
        systemVoice = process
        publishMute()
        onSpeakingChange?(true)
        queued.forEach { onLineStart?($0.line) }
        logger.notice("voiceReply playback=started voice=system")
        let writer = input.fileHandleForWriting, data = Data(text.utf8), logger = logger
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .userInitiated).async {
            do { try writer.write(contentsOf: data) } catch {
                if process.isRunning { process.terminate(); logger.error("voiceReply playback=failed voice=system") }
            }
            try? writer.close()
        }
        return true
    }
    #endif

    func stop() {
        #if os(macOS)
        stopCall()
        if let systemVoice, systemVoice.isRunning { systemVoice.terminate() }
        systemVoice = nil
        systemQueue.removeAll()
        #endif
        utterances.removeAll()
        lines.removeAll()
        startedUtterances.removeAll()
        avSpeechAnswers.removeAll()
        systemAnswers.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        #if os(iOS)
        releasePlayback()
        #endif
        publishMute()
        onSpeakingChange?(false)
    }

    #if os(iOS)
    private func activatePlayback() -> Bool {
        if PhoneCallAudio.active { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true, options: [])
        } catch {
            logger.error("voiceReply session=failed \(error.localizedDescription, privacy: .public)")
            return false
        }
        ownsPlayback = true
        return true
    }

    private func releasePlayback() {
        guard ownsPlayback else { return }
        ownsPlayback = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    #endif

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.utterances.contains(where: { $0 === utterance }) else { return }
            self.startedUtterances.insert(ObjectIdentifier(utterance))
            if let line = self.lines.first(where: { $0.utterances.first === utterance }) { self.onLineStart?(line.line) }
            self.logger.notice("voiceReply playback=started")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, let index = self.utterances.firstIndex(where: { $0 === utterance }) else { return }
            self.utterances.remove(at: index)
            self.startedUtterances.remove(ObjectIdentifier(utterance))
            self.lines.removeAll { line in line.utterances.allSatisfy { spoken in !self.utterances.contains { $0 === spoken } } }
            if self.utterances.isEmpty {
                #if os(iOS)
                self.releasePlayback()
                #endif
                self.onSpeakingChange?(false)
            }
            self.logger.notice("voiceReply playback=finished")
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, let index = self.utterances.firstIndex(where: { $0 === utterance }) else { return }
            self.utterances.remove(at: index)
            if self.utterances.isEmpty { self.onSpeakingChange?(false) }
        }
    }
}

package enum ReplyVoices {
    package static let languages = ["ko-KR", "en-US"]

    package static func key(_ language: String) -> String { "darvis.voice.\(language)" }

    package static let system = "system"

    package static func usesSystemVoice(_ language: String) -> Bool {
        UserDefaults.standard.string(forKey: key(language)) == system
    }

    package static func choices(for language: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == language && !$0.identifier.hasPrefix("com.apple.speech.synthesis.voice.")
                && !$0.identifier.hasPrefix("com.apple.eloquence.") }
            .sorted { $0.quality.rawValue != $1.quality.rawValue ? $0.quality.rawValue > $1.quality.rawValue : $0.name < $1.name }
    }

    package static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if let identifier = UserDefaults.standard.string(forKey: key(language)), !identifier.isEmpty,
           let chosen = AVSpeechSynthesisVoice(identifier: identifier), chosen.language == language {
            return chosen
        }
        return choices(for: language).first ?? AVSpeechSynthesisVoice(language: language)
    }

    package static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return "\(voice.name) · 프리미엄"
        case .enhanced: return "\(voice.name) · 향상"
        default: return voice.name
        }
    }
}

package enum SpokenReply {
    package struct LanguageRun: Equatable {
        package var text: String
        package let language: String
    }

    package static func isMixedLanguage(_ text: String) -> Bool {
        text.range(of: "[가-힣ㄱ-ㆎ]", options: .regularExpression) != nil
            && text.range(of: "[A-Za-z]", options: .regularExpression) != nil
    }

    package static func languageRuns(_ text: String) -> [LanguageRun] {
        guard isMixedLanguage(text) else { return [.init(text: text, language: voiceLanguage(for: text))] }
        let pattern = #"[A-Za-z][A-Za-z0-9]*(?:[ \t’'._:/+&-]+[A-Za-z0-9]+)*"#
        let expression = try! NSRegularExpression(pattern: pattern)
        let source = text as NSString
        var result: [LanguageRun] = [], cursor = 0
        for match in expression.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let prefix = source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            var english = source.substring(with: match.range)
            if !prefix.isEmpty {
                if prefix.rangeOfCharacter(from: .alphanumerics) == nil {
                    if !result.isEmpty { result[result.count - 1].text += prefix }
                    else { english = prefix + english }
                } else { result.append(.init(text: prefix, language: "ko-KR")) }
            }
            if result.last?.language == "en-US" { result[result.count - 1].text += english }
            else { result.append(.init(text: english, language: "en-US")) }
            cursor = NSMaxRange(match.range)
        }
        let tail = source.substring(from: cursor)
        if !tail.isEmpty {
            if tail.rangeOfCharacter(from: .alphanumerics) == nil, !result.isEmpty { result[result.count - 1].text += tail }
            else { result.append(.init(text: tail, language: "ko-KR")) }
        }
        return result
    }

    package static let rate: Float = 0.53
    package static let systemWordsPerMinute = 205
    package static let sentencePause: TimeInterval = 0.08

    package static func paced(_ text: String) -> [String] {
        let flat = text.replacingOccurrences(of: "[,，、]\\s+", with: " ", options: .regularExpression)
        var sentences: [String] = [], current = ""
        let characters = Array(flat)
        for index in characters.indices {
            current.append(characters[index])
            let end = ".!?。！？".contains(characters[index])
                && (index + 1 == characters.count || characters[index + 1].isWhitespace)
            if end {
                let sentence = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty { sentences.append(sentence) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { sentences.append(rest) }
        return sentences
    }

    package static func voiceLanguage(for text: String) -> String {
        ReplyLanguage.isEnglish(text) ? "en-US" : "ko-KR"
    }

    package static func text(for record: TaskRecord) -> String? {
        let source: String
        switch record.status {
        case .completed:
            let summary = record.codexSummary?.state == .ready ? record.codexSummary?.text : nil
            source = nonempty(summary) ?? nonempty(record.research?.summary)
                ?? nonempty(record.result) ?? "요청을 완료했어요. 자세한 내용은 화면에서 확인해 주세요."
        case .failed:
            source = "요청을 완료하지 못했어요. " + (nonempty(record.error) ?? "화면에서 실패 원인을 확인해 주세요.") // copy:voice
        default: return nil
        }
        guard !holdsSecret(source) else { return secretNotice }
        let plain = plainText(source)
        guard !plain.isEmpty else { return "결과는 화면에서 확인해 주세요." } // copy:voice
        let attribution = record.agentConversation == true && record.status == .completed ? "\(record.kind == .claude ? "클로드" : "코덱스") 답변이에요. " : "" // copy:voice
        guard plain.count > 420 else { return attribution + plain }
        let prefix = String(plain.prefix(420))
        let end = prefix.lastIndex(where: { ".!?。".contains($0) })
        let excerpt = end.map { String(prefix[...$0]) } ?? prefix + "…"
        return attribution + excerpt + " 나머지 내용은 화면에서 확인해 주세요." // copy:voice
    }

    package static let secretNotice = "답에 인증키로 보이는 내용이 있어요. 나머지는 화면에서 확인해 주세요." // copy:voice

    package static func holdsSecret(_ raw: String) -> Bool {
        if SecretText.containsCredentials(raw) || SecretText.scrub(raw) != raw { return true }
        let edges = CharacterSet(charactersIn: ".,;:!?()[]{}<>\"'`“”‘’")
        return raw.split(whereSeparator: \.isWhitespace).contains { word in
            let token = word.trimmingCharacters(in: edges)
            return token.count >= 44 && !token.allSatisfy(\.isHexDigit)
                && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) }
        }
    }

    package static func plainText(_ source: String) -> String {
        source
            .replacingOccurrences(of: "(?s)```.*?```", with: " 코드 내용은 화면에서 확인해 주세요. ", options: .regularExpression)
            .replacingOccurrences(of: "!?\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "https?://\\S+", with: "링크", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^\\s{0,3}(?:#{1,6}\\s+|[-*+]\\s+|>\\s*)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[*_`~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonempty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
