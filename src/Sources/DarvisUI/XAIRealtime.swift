#if os(macOS)
import AVFoundation
import Foundation
import DarvisCore
import OSLog
import os

package enum XAIRealtimeState: Equatable, Sendable {
    case off, connecting, listening, speaking, needsKey, blocked(reason: String), failed(String)
    case reconnecting(attempt: Int)

    package var line: String? {
        switch self {
        case .off: nil
        case .connecting: "연결 중"
        case .listening: "듣는 중 · xAI 실시간"
        case .speaking: "말하는 중"
        case .needsKey: "xAI 키 필요"
        case .blocked(let reason): "xAI 실시간을 쓸 수 없어요 (\(Self.plainReason(reason)))"
        case .failed(let reason): "xAI 실시간이 끊겼어요 (\(reason))"
        case .reconnecting(let attempt): "다시 연결 중 (\(attempt)/\(XAIRealtimeSession.defaultRetryWaits.count))"
        }
    }

    package var isLive: Bool { self == .listening || self == .speaking }

    static func plainReason(_ reason: String) -> String {
        switch reason {
        case "HTTP 401", "HTTP 403": "키 거절됨 · 설정에서 xAI 키 확인"
        case "timeout": "응답 없음"
        default: reason
        }
    }
}

package enum XAIRealtimeFailure: Error, Equatable {
    case http(Int)
}

package protocol XAIRealtimeSocket: AnyObject, Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

package enum XAIRealtimeAPI {
    package static let url = URL(string: "wss://api.x.ai/v1/realtime?model=grok-voice-latest")!
    package static let sampleRate = 24_000

    package static func request(key: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    package static func sessionUpdate(voice: String, instructions: String, tools: [[String: Any]] = []) -> [String: Any] {
        let format: [String: Any] = ["type": "audio/pcm", "rate": sampleRate]
        var session: [String: Any] = ["voice": voice, "instructions": instructions,
                                      "turn_detection": ["type": "server_vad"],
                                      "audio": ["input": ["format": format], "output": ["format": format]]]
        if !tools.isEmpty { session["tools"] = tools; session["tool_choice"] = "auto" }
        return ["type": "session.update", "session": session]
    }

    package static func functionCall(_ event: [String: Any]) -> (callID: String, name: String, arguments: String)? {
        guard event["type"] as? String == "response.function_call_arguments.done",
              let callID = event["call_id"] as? String, !callID.isEmpty,
              let name = event["name"] as? String, !name.isEmpty else { return nil }
        return (callID, name, event["arguments"] as? String ?? "{}")
    }

    package static func toolOutput(callID: String, output: String) -> [String: Any] {
        ["type": "conversation.item.create",
         "item": ["type": "function_call_output", "call_id": callID, "output": output] as [String: Any]]
    }

    package static func note(_ text: String) -> [String: Any] {
        ["type": "conversation.item.create",
         "item": ["type": "message", "role": "user",
                  "content": [["type": "input_text", "text": "[Darvis 알림] " + (holdsSecret(text) ? heldText : text)]]] as [String: Any]]
    }

    package static let responseCreate: [String: Any] = ["type": "response.create"]

    package static func append(_ pcm: Data) -> [String: Any] {
        ["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()]
    }

    package static let instructions = "너는 Darvis야. 통화하듯 짧고 자연스럽게 말해. 사용자가 한국어로 말하면 한국어로, 영어로 말하면 영어로 답해." // copy:prompt

    package static func instructions(base: String = instructions, recap: String?) -> String {
        guard let recap, !recap.isEmpty, !holdsSecret(recap) else { return base }
        return base + "\n\n" + recap
    }

    package static let heldText = CallRecap.heldText

    package static func holdsSecret(_ raw: String) -> Bool { CallRecap.holdsSecret(raw) }

    package static func bounded(_ text: String, limit: Int, sources: [String?] = []) -> String {
        guard !holdsSecret(text), !sources.contains(where: { $0.map(holdsSecret) ?? false }) else { return heldText }
        return String(SecretText.scrub(text).prefix(limit))
    }

    package static func frame(_ event: [String: Any]) -> String {
        framesCounter.withLock { $0 += 1 }
        let isAudio = event["type"] as? String == "input_audio_buffer.append"
        var gated: [String: Any] = [:]
        for (key, value) in event { gated[key] = isAudio && key == "audio" ? value : held(value) }
        return json(gated)
    }

    package static var framesMade: Int { framesCounter.withLock { $0 } }
    private static let framesCounter = OSAllocatedUnfairLock(initialState: 0)

    package static func transmit(_ event: [String: Any], on socket: any XAIRealtimeSocket) async throws {
        try await socket.send(frame(event))
    }

    private static func held(_ value: Any) -> Any {
        switch value {
        case let text as String: return holdsSecret(text) ? heldText : text
        case let object as [String: Any]: return object.mapValues(held)
        case let list as [Any]: return list.map(held)
        default: return value
        }
    }

    private static func json(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

@MainActor
package final class XAIRealtimeSession {
    package typealias Connect = @MainActor (URLRequest) async throws -> any XAIRealtimeSocket
    package typealias Sleep = @MainActor (Duration) async throws -> Void
    package nonisolated static let defaultRetryWaits: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]

    package private(set) var state: XAIRealtimeState = .off { didSet { if state != oldValue { onState?(state) } } }
    package private(set) var refusal: (stage: String, message: String)?
    package var onState: ((XAIRealtimeState) -> Void)?
    package var onTrace: ((String, String?) -> Void)?
    package var onReplyAudio: ((Data) -> Void)?

    private let key: () -> String?
    private let connect: Connect
    private let wait: Duration
    private let voice: String
    private let instructions: String
    private let tools: [[String: Any]]
    private let fileSource: HandsFreeFileSource?
    private let retryWaits: [Duration]
    private let sleep: Sleep
    private var heldKey: String?
    package var holdsKey: Bool { heldKey != nil }
    private var attemptToken = 0
    private var attemptOutcome: CheckedContinuation<AttemptOutcome, Never>?
    private var attemptConnect: Task<Void, Never>?
    private enum AttemptOutcome { case live, failed, refused(reason: String, stage: String, message: String), stopped }
    package var onToolCall: ((String, String) async -> String)?
    private var toolCalls: Set<String> = []
    private var answerAfterResponse = false
    private var answerRequested = false
    private var stops = 0
    package var onUndeliveredToolOutput: ((String) -> Void)?
    private var socket: (any XAIRealtimeSocket)?
    private var run: Task<Void, Never>?
    private var receiving: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var audioOut: AsyncStream<XAIRealtimeMic.Chunk>.Continuation?
    private var mic: XAIRealtimeMic?
    private var player: VoiceAudioPlayer?
    private var started = false
    private var claimed = false
    private var muted = false
    private var heldByOthers = false
    private var recordingHeld = false
    private var recordingResponses: Set<String> = []
    private var recordingUnknown = false
    private var arbiterObservation: UUID?
    private var currentResponse: String?
    private var silencedResponses: Set<String> = []
    private var silencingUnknown = false
    private var responseOpen = false
    private var silencingNext = false
    package private(set) var uploadedChunks = 0
    private var chunksAtStop = 0
    private var silencingEndsOnUnmute = false
    private var configurationObserver: (any NSObjectProtocol)?
    private var micStartedAt = Date.distantPast
    private var deferredRestart: Task<Void, Never>?
    package static let competingOwners: Set<String> = Set(["talk", "text-grab"]).union(MicrophoneArbiter.recordingOwners)
    private let log = Logger(subsystem: "app.darvis", category: "XAIRealtime")

    package init(key: @escaping () -> String?, connect: @escaping Connect = XAIRealtimeSession.urlSessionConnect,
                 wait: Duration = .seconds(15), voice: String = CloudVoice.voice(.xAI),
                 instructions: String = XAIRealtimeAPI.instructions, tools: [[String: Any]] = [],
                 fileSource: HandsFreeFileSource? = nil, retryWaits: [Duration] = XAIRealtimeSession.defaultRetryWaits,
                 sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.key = key
        self.retryWaits = retryWaits
        self.sleep = sleep
        self.connect = connect
        self.wait = wait
        self.voice = voice
        self.instructions = instructions
        self.tools = tools
        self.fileSource = fileSource
    }

    package nonisolated static let urlSessionConnect: Connect = { request in try await URLSessionRealtimeSocket.open(request) }

    package func start() {
        guard !started else { return }
        started = true
        guard let key = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            state = .needsKey
            onTrace?("realtime", "needs key")
            return
        }
        heldKey = key
        state = .connecting
        onTrace?("realtime", "connecting")
        run = Task { [weak self] in await self?.open(key) }
    }

    package func setMuted(_ on: Bool) {
        muted = on
        if !on, silencingEndsOnUnmute { silencingNext = false; silencingEndsOnUnmute = false }
        applyGate()
    }

    package func stopListening() {
        stops += 1
        chunksAtStop = uploadedChunks
        muted = true
        applyGate()
        guard state == .speaking || responseOpen else {
            player?.stop()
            if state.isLive { silencingNext = true; silencingEndsOnUnmute = false }
            return
        }
        sendCancel(currentResponse)
        silenceOutput()
        if state.isLive { silencingNext = true; silencingEndsOnUnmute = true }
        if state == .speaking { state = .listening }
    }

    private func sendCancel(_ response: String?) {
        guard let socket else { return }
        var cancel: [String: Any] = ["type": "response.cancel"]
        if let response { cancel["response_id"] = response }
        Task { try? await XAIRealtimeAPI.transmit(cancel, on: socket) }
        onTrace?("realtime", "response.cancel sent")
    }

    private func silenceOutput() {
        player?.stop()
        if let currentResponse { silencedResponses.insert(currentResponse) } else if responseOpen { silencingUnknown = true }
    }

    private func isSilenced(_ response: String?) -> Bool {
        if let response {
            if silencedResponses.contains(response) { return true }
            if response != currentResponse { silencingUnknown = false; currentResponse = response }
            if silencingNext { silencingNext = false; silencedResponses.insert(response); sendCancel(response); return true }
            return false
        }
        if silencingNext, !silencingUnknown { silencingNext = false; silencingUnknown = true; sendCancel(nil) }
        return silencingUnknown
    }

    package var uploading: Bool { !muted && !heldByOthers }

    private func applyGate() {
        let open = uploading
        guard let mic else { return }
        let wasOpen = !mic.muted
        mic.muted = !open
        if wasOpen, !open, let socket {
            Task { try? await XAIRealtimeAPI.transmit(["type": "input_audio_buffer.clear"], on: socket) }
        }
    }

    private func observeArbiter() {
        guard arbiterObservation == nil else { return }
        heldByOthers = !MicrophoneArbiter.shared.claims.isDisjoint(with: Self.competingOwners)
        recordingHeld = MicrophoneArbiter.isRecording(MicrophoneArbiter.shared.claims)
        arbiterObservation = MicrophoneArbiter.shared.observe { [weak self] claims in
            guard let self else { return }
            let recording = MicrophoneArbiter.isRecording(claims)
            if recording != self.recordingHeld {
                self.recordingHeld = recording
                if recording { self.recordingTookMicrophone() }
            }
            let held = !claims.isDisjoint(with: Self.competingOwners)
            guard held != self.heldByOthers else { return }
            self.heldByOthers = held
            self.onTrace?("realtime", held ? "paused (microphone in use)" : "resumed")
            self.applyGate()
        }
    }

    private func recordingTookMicrophone() {
        onTrace?("realtime", "silenced (recording)")
        let alreadyStopped = currentResponse.map { silencedResponses.contains($0) } ?? silencingUnknown
        guard state == .speaking || responseOpen, !alreadyStopped else { player?.stop(); return }
        sendCancel(currentResponse)
        silenceOutput()
        if state == .speaking { state = .listening }
    }

    private func heldForRecording(_ response: String?) -> Bool {
        if let response {
            if recordingHeld, !silencedResponses.contains(response) { recordingResponses.insert(response) }
            return recordingHeld || recordingResponses.contains(response)
        }
        if recordingHeld, !silencingUnknown { recordingUnknown = true }
        return recordingHeld || recordingUnknown
    }

    package func stop() {
        attemptToken += 1
        run?.cancel(); run = nil
        timer?.cancel(); timer = nil
        receiving?.cancel(); receiving = nil
        attemptConnect?.cancel(); attemptConnect = nil
        resolveAttempt(.stopped)
        stopAudio()
        socket?.close(); socket = nil
        heldKey = nil
        state = .off
    }

    private func open(_ key: String) async {
        let request = XAIRealtimeAPI.request(key: key)
        onTrace?("realtime request", XAIKey.logLine(request))
        let socket: any XAIRealtimeSocket
        do {
            socket = try await connect(request)
        } catch XAIRealtimeFailure.http(let status) {
            guard !Task.isCancelled, state == .connecting else { return }
            block("HTTP \(status)", stage: "upgrade", message: "")
            return
        } catch {
            guard !Task.isCancelled, state == .connecting else { return }
            let code = (error as? URLError)?.code
            block(code == .timedOut ? "timeout" : "closed \(code?.rawValue ?? -1)", stage: "upgrade",
                  message: XAIKey.redact(error.localizedDescription, key: key))
            return
        }
        guard !Task.isCancelled, state == .connecting else { socket.close(); return }
        self.socket = socket
        receiving = Task { [weak self] in await self?.receiveLoop(socket, key: key) }
        timer = Task { [weak self, wait] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.state == .connecting else { return }
            self.block("timeout", stage: "wait", message: "no session.updated or error within \(wait)")
        }
        do {
            try await XAIRealtimeAPI.transmit(XAIRealtimeAPI.sessionUpdate(voice: voice, instructions: instructions, tools: tools), on: socket)
            onTrace?("realtime", "session.update sent")
        } catch {
            guard state == .connecting else { return }
            block("closed", stage: "session.update", message: XAIKey.redact(error.localizedDescription, key: key))
        }
    }

    private func receiveLoop(_ socket: any XAIRealtimeSocket, key: String) async {
        while !Task.isCancelled {
            let text: String
            do { text = try await socket.receive() } catch {
                switch state {
                case .connecting: block("closed", stage: "wait", message: XAIKey.redact(error.localizedDescription, key: key))
                case .listening, .speaking:
                    if self.socket === socket { dropped() }
                case .reconnecting:
                    if self.socket === socket { resolveAttempt(.failed) }
                default: break
                }
                return
            }
            guard self.socket === socket else { return }
            handle(text, key: key)
        }
    }

    private func handle(_ text: String, key: String) {
        guard let event = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "session.updated":
            if case .reconnecting = state { timer?.cancel(); timer = nil; resolveAttempt(.live); return }
            guard state == .connecting else { return }
            timer?.cancel(); timer = nil
            onTrace?("realtime", "session.updated")
            startAudio()
        case "response.created":
            answerRequested = false
            let id = (event["response"] as? [String: Any])?["id"] as? String
            silencingUnknown = false
            recordingUnknown = recordingHeld && id == nil
            if recordingHeld, let id { recordingResponses.insert(id) }
            currentResponse = id
            responseOpen = true
            if silencingNext {
                silencingNext = false
                if let id { silencedResponses.insert(id) } else { silencingUnknown = true }
                sendCancel(id)
            }
        case "response.output_audio.delta", "response.audio.delta":
            let response = event["response_id"] as? String
            guard state.isLive, !heldForRecording(response), !isSilenced(response) else { return }
            guard let delta = event["delta"] as? String, let pcm = Data(base64Encoded: delta), !pcm.isEmpty else { return }
            responseOpen = true
            onReplyAudio?(pcm)
            if state == .listening { state = .speaking; onTrace?("realtime", "speaking") }
            do { try player?.enqueue(pcm) } catch { log.error("realtime playback: \(error.localizedDescription, privacy: .public)") }
        case "response.done":
            onTrace?("realtime", "response.done")
            let id = (event["response"] as? [String: Any])?["id"] as? String
            responseOpen = false
            if let id { recordingResponses.remove(id) } else { recordingUnknown = false }
            if answerAfterResponse {
                answerAfterResponse = false
                answerRequested = true
                Task { @MainActor [weak self] in await self?.send(XAIRealtimeAPI.responseCreate) }
            }
            if let id, silencedResponses.remove(id) != nil { if currentResponse == id { currentResponse = nil }; return }
            if id == nil, silencingUnknown { silencingUnknown = false; currentResponse = nil; return }
            if id == nil || id == currentResponse { currentResponse = nil }
            player?.finish { [weak self] in
                guard let self, self.state == .speaking else { return }
                self.state = .listening
            }
        case "response.function_call_arguments.done":
            guard state.isLive, let call = XAIRealtimeAPI.functionCall(event), let onToolCall,
                  toolCalls.insert(call.callID).inserted else { return }
            guard !stoppedResponse(event["response_id"] as? String) else { onTrace?("realtime tool dropped", call.name); return }
            onTrace?("realtime tool", call.name)
            let socket = self.socket, stopsAtCall = stops
            Task { @MainActor [weak self] in
                guard let self, self.stops == stopsAtCall else { return }
                let output = await onToolCall(call.name, call.arguments)
                guard let socket, self.socket === socket, self.state.isLive else { self.onUndeliveredToolOutput?(output); return }
                guard self.stops == stopsAtCall else { return }
                if !(await self.deliver(XAIRealtimeAPI.toolOutput(callID: call.callID, output: output))) { self.onUndeliveredToolOutput?(output) }
            }
        case "input_audio_buffer.speech_started":
            if uploading && uploadedChunks > chunksAtStop {
                onTrace?("realtime", "speech started")
                silencingNext = false
            } else {
                onTrace?("realtime", "speech started (before stop)")
            }
            if state == .speaking { silenceOutput(); state = .listening }
        case "error":
            let error = event["error"] as? [String: Any]
            let code = (error?["code"] as? String) ?? (error?["type"] as? String) ?? "unknown"
            let message = String(XAIKey.redact((error?["message"] as? String) ?? "", key: key).prefix(120))
            if code == "conversation_already_has_active_response" { answerRequested = false; answerAfterResponse = true }
            if state == .connecting { block("error \(code)", stage: "session.update", message: message) }
            else if case .reconnecting = state { resolveAttempt(.refused(reason: "error \(code)", stage: "session.update", message: message)) }
            else if Self.harmlessErrors.contains(code) { onTrace?("realtime error", "\(code): \(message)") }
            else {
                onTrace?("realtime error", "\(code): \(message)")
                log.notice("xAI realtime error: \(code, privacy: .public)")
                fail("error \(code)")
            }
        default:
            break
        }
    }

    @discardableResult
    package func inform(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state.isLive, !text.isEmpty else { return false }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !(await self.deliver(XAIRealtimeAPI.note(text))) { self.onUndeliveredToolOutput?(text) }
        }
        return true
    }

    private func stoppedResponse(_ response: String?) -> Bool {
        if let response { return silencedResponses.contains(response) }
        return silencingUnknown || silencingNext
    }

    @discardableResult
    private func deliver(_ item: [String: Any]) async -> Bool {
        guard await send(item) else { return false }
        if responseOpen || answerRequested { answerAfterResponse = true; return true }
        answerRequested = true
        await send(XAIRealtimeAPI.responseCreate)
        return true
    }

    @discardableResult
    private func send(_ event: [String: Any]) async -> Bool {
        guard let socket else { return false }
        do { try await XAIRealtimeAPI.transmit(event, on: socket); return true } catch {
            log.error("realtime send: \(error.localizedDescription, privacy: .public)")
            if self.socket === socket, state.isLive { dropped() }
            return false
        }
    }

    package static let harmlessErrors: Set<String> = [
        "response_cancel_not_active", "cancel_not_active", "response_not_found",
        "input_audio_buffer_commit_empty", "conversation_already_has_active_response",
    ]

    private func fail(_ reason: String) {
        timer?.cancel(); timer = nil
        receiving?.cancel(); receiving = nil
        stopAudio()
        socket?.close(); socket = nil
        heldKey = nil
        state = .failed(reason)
    }

    private func block(_ reason: String, stage: String, message: String) {
        refusal = (stage, String(message.prefix(120)))
        timer?.cancel(); timer = nil
        stopAudio()
        socket?.close(); socket = nil
        heldKey = nil
        state = .blocked(reason: reason)
        onTrace?("realtime blocked", "\(reason) at \(stage)")
        log.notice("xAI realtime blocked: \(reason, privacy: .public) at \(stage, privacy: .public)")
    }

    private func dropped() {
        guard state.isLive, let key = heldKey else { fail("연결 끊김"); return }
        onTrace?("realtime", "dropped; reconnecting")
        log.notice("xAI realtime socket dropped; reconnecting")
        timer?.cancel(); timer = nil
        receiving?.cancel(); receiving = nil
        stopAudio()
        socket?.close(); socket = nil
        answerRequested = false; answerAfterResponse = false
        run?.cancel()
        state = .reconnecting(attempt: 1)
        run = Task { [weak self] in await self?.reconnect(key) }
    }

    private func reconnect(_ key: String) async {
        for (index, delay) in retryWaits.enumerated() {
            let attempt = index + 1
            state = .reconnecting(attempt: attempt)
            onTrace?("realtime", "reconnecting \(attempt)")
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, state == .reconnecting(attempt: attempt) else { return }
            let outcome = await tryOnce(key)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .live:
                attemptConnect = nil
                onTrace?("realtime", "reconnected")
                startAudio()
                return
            case .refused(let reason, let stage, let message):
                discardAttempt()
                block(reason, stage: stage, message: message)
                return
            case .stopped:
                return
            case .failed:
                discardAttempt()
            }
        }
        guard !Task.isCancelled, case .reconnecting = state else { return }
        fail("연결 끊김")
    }

    private func tryOnce(_ key: String) async -> AttemptOutcome {
        attemptToken += 1
        let token = attemptToken
        let request = XAIRealtimeAPI.request(key: key)
        return await withCheckedContinuation { (outcome: CheckedContinuation<AttemptOutcome, Never>) in
            attemptOutcome = outcome
            timer = Task { [weak self, wait] in
                do { try await Task.sleep(for: wait) } catch { return }
                guard let self, self.attemptToken == token else { return }
                self.onTrace?("realtime", "reconnect timeout")
                self.resolveAttempt(.failed)
            }
            attemptConnect = Task { [weak self, connect] in
                let socket: any XAIRealtimeSocket
                do {
                    socket = try await connect(request)
                } catch XAIRealtimeFailure.http(let status) {
                    guard let self, self.attemptToken == token else { return }
                    self.resolveAttempt(status == 401 || status == 403
                                        ? .refused(reason: "HTTP \(status)", stage: "upgrade", message: "") : .failed)
                    return
                } catch {
                    guard let self, self.attemptToken == token else { return }
                    self.resolveAttempt(.failed)
                    return
                }
                guard let self, self.attemptToken == token, self.attemptOutcome != nil else { socket.close(); return }
                self.socket = socket
                self.receiving = Task { [weak self] in await self?.receiveLoop(socket, key: key) }
                do {
                    try await XAIRealtimeAPI.transmit(XAIRealtimeAPI.sessionUpdate(voice: self.voice, instructions: self.instructions,
                                                                                   tools: self.tools), on: socket)
                    self.onTrace?("realtime", "session.update sent")
                } catch {
                    guard self.attemptToken == token, self.socket === socket else { return }
                    self.resolveAttempt(.failed)
                }
            }
        }
    }

    private func resolveAttempt(_ outcome: AttemptOutcome) {
        guard let continuation = attemptOutcome else { return }
        attemptOutcome = nil
        continuation.resume(returning: outcome)
    }

    private func discardAttempt() {
        attemptToken += 1
        attemptConnect?.cancel(); attemptConnect = nil
        timer?.cancel(); timer = nil
        receiving?.cancel(); receiving = nil
        socket?.close(); socket = nil
    }

    private func startAudio() {
        guard let socket else { return }
        let (stream, continuation) = AsyncStream<XAIRealtimeMic.Chunk>.makeStream(bufferingPolicy: .bufferingNewest(200))
        audioOut = continuation
        player = VoiceAudioPlayer(startFrames: 4_800)
        observeArbiter()
        let mic = XAIRealtimeMic(source: fileSource) { chunk in continuation.yield(chunk) }
        mic.muted = !uploading
        sending = Task { [weak self] in
            for await chunk in stream {
                guard let self, self.uploading, chunk.epoch == mic.epoch else { continue }
                do { try await XAIRealtimeAPI.transmit(XAIRealtimeAPI.append(chunk.pcm), on: socket) } catch {
                    if self.socket === socket, self.state.isLive { self.dropped() }
                    return
                }
                self.uploadedChunks += 1
            }
        }
        do {
            try mic.start()
            self.mic = mic
            micStartedAt = Date()
            if let engine = mic.engineObject {
                configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                               queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.inputConfigurationChanged() }
                }
            }
            if fileSource == nil { MicrophoneArbiter.shared.claim("realtime"); claimed = true }
            state = .listening
            onTrace?("realtime", "listening")
        } catch {
            block("microphone", stage: "wait", message: error.localizedDescription)
        }
    }

    package func inputConfigurationChanged() {
        guard state.isLive, let mic, !mic.isRunning else { return }
        if Date().timeIntervalSince(micStartedAt) < 1, deferredRestart == nil {
            deferredRestart = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.1))
                guard let self, !Task.isCancelled else { return }
                self.deferredRestart = nil
                self.inputConfigurationChanged()
            }
            return
        }
        guard deferredRestart == nil else { return }
        onTrace?("realtime", "input changed; restarting capture")
        log.notice("xAI realtime input configuration changed; restarting capture")
        mic.stop()
        do {
            try mic.start()
            micStartedAt = Date()
        } catch {
            fail("마이크")
        }
    }

    private func stopAudio() {
        deferredRestart?.cancel(); deferredRestart = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver); self.configurationObserver = nil }
        mic?.stop(); mic = nil
        audioOut?.finish(); audioOut = nil
        sending?.cancel(); sending = nil
        player?.stop(); player = nil
        currentResponse = nil; silencedResponses.removeAll(); silencingUnknown = false; responseOpen = false
        silencingNext = false; silencingEndsOnUnmute = false; chunksAtStop = 0
        recordingResponses.removeAll(); recordingUnknown = false
        if let arbiterObservation { MicrophoneArbiter.shared.stopObserving(arbiterObservation); self.arbiterObservation = nil }
        if claimed { MicrophoneArbiter.shared.release("realtime"); claimed = false }
    }
}

final class XAIRealtimeMic: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let source: HandsFreeFileSource?
    struct Chunk: Sendable { let pcm: Data; let epoch: Int }
    private let output: (Chunk) -> Void
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private var pending = Data()
    private var hasTap = false
    private var _muted = false
    private var _epoch = 0
    var muted: Bool {
        get { lock.withLock { _muted } }
        set { lock.withLock { if newValue, !_muted { _epoch += 1 }; _muted = newValue; if newValue { pending.removeAll() } } }
    }
    var epoch: Int { lock.withLock { _epoch } }
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(XAIRealtimeAPI.sampleRate), channels: 1, interleaved: true)!
    private static let chunkBytes = XAIRealtimeAPI.sampleRate / 10 * 2

    init(source: HandsFreeFileSource?, output: @escaping (Chunk) -> Void) {
        self.source = source
        self.output = output
    }

    func start() throws {
        if let source {
            source.attach { [weak self] buffer, _ in self?.receive(buffer) }
            return
        }
        guard AVCaptureDevice.default(for: .audio) != nil else { throw HandsFreeFailure.microphone }
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        let hardware = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, hardware.sampleRate > 0, hardware.channelCount > 0 else {
            try? input.setVoiceProcessingEnabled(false)
            throw HandsFreeFailure.microphone
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.receive(buffer) }
        hasTap = true
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
    }

    var engineObject: AVAudioEngine? { source == nil ? engine : nil }
    var isRunning: Bool { source.map { $0.isAttached } ?? engine.isRunning }

    func stop() {
        if let source { source.detach() }
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        engine.stop()
        if source == nil, engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
        lock.withLock { pending.removeAll() }
    }

    private func receive(_ raw: AVAudioPCMBuffer) {
        guard let mono = HandsFreeAudio.mono(raw) else { return }
        MicLevel.shared.feed(mono)
        let (chunks, epoch): ([Data], Int) = lock.withLock {
            if converterInput != mono.format {
                converter = AVAudioConverter(from: mono.format, to: target)
                converterInput = mono.format
            }
            guard !_muted, let converter else { return ([], _epoch) }
            let capacity = AVAudioFrameCount(Double(mono.frameLength) * target.sampleRate / mono.format.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return ([], _epoch) }
            var given = false
            var error: NSError?
            _ = converter.convert(to: out, error: &error) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return mono
            }
            guard out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return ([], _epoch) }
            pending.append(Data(bytes: samples, count: Int(out.frameLength) * 2))
            var ready: [Data] = []
            while pending.count >= Self.chunkBytes {
                ready.append(pending.prefix(Self.chunkBytes))
                pending.removeFirst(Self.chunkBytes)
            }
            return (ready, _epoch)
        }
        for chunk in chunks { output(Chunk(pcm: Data(chunk), epoch: epoch)) }
    }
}

package enum XAIRealtimeSockets {
    package static var alive: Int { counter.withLock { $0 } }
    static let counter = OSAllocatedUnfairLock(initialState: 0)
}

final class URLSessionRealtimeSocket: NSObject, XAIRealtimeSocket, URLSessionWebSocketDelegate, @unchecked Sendable {
    override init() { XAIRealtimeSockets.counter.withLock { $0 += 1 }; super.init() }
    deinit { XAIRealtimeSockets.counter.withLock { $0 -= 1 } }
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private var opened: CheckedContinuation<Void, Error>?

    static func open(_ request: URLRequest) async throws -> any XAIRealtimeSocket {
        let socket = URLSessionRealtimeSocket()
        socket.session = URLSession(configuration: .ephemeral, delegate: socket, delegateQueue: nil)
        socket.task = socket.session.webSocketTask(with: request)
        socket.task.maximumMessageSize = 16 * 1_024 * 1_024
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    socket.lock.withLock { socket.opened = continuation }
                    socket.task.resume()
                }
            } onCancel: { socket.close() }
        } catch {
            socket.close()
            throw error
        }
        return socket
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        resumeOpen(.success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        if let status, status != 101 { resumeOpen(.failure(XAIRealtimeFailure.http(status))) }
        else { resumeOpen(.failure(error ?? URLError(.networkConnectionLost))) }
    }

    private func resumeOpen(_ result: Result<Void, Error>) {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock { let c = opened; opened = nil; return c }
        continuation?.resume(with: result)
    }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() {
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        resumeOpen(.failure(CancellationError()))
    }
}
#endif
