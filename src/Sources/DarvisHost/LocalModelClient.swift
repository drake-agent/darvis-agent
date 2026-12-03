import Foundation
import DarvisCore

public struct LocalModelClient: Sendable {
    private let port: Int
    public init(port: Int = 8080) { self.port = port }

    private func endpoint(_ path: String) throws -> URL {
        guard (1...65535).contains(port), let url = URL(string: "http://127.0.0.1:\(port)/v1/\(path)") else { throw DarvisError.invalidRequest }
        return url
    }

    public func modelID() async throws -> String {
        if let cached = LocalModelIDs.shared.get(port) { return cached }
        do {
            let data = try await ResearchHTTP.data(URLRequest(url: endpoint("models")), limit: 32_000, timeout: 8)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = object["data"] as? [[String: Any]], models.count == 1,
                  let id = models.first?["id"] as? String, !id.isEmpty, id.utf8.count <= 200,
                  id.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw DarvisError.unsupported("로컬 모델 확인 실패 · Mac 로컬 모델 설정 확인")
            }
            LocalModelIDs.shared.store(id, port: port)
            return id
        } catch {
            LocalModelIDs.shared.clear(port)
            try Task.checkCancellation()
            if let error = error as? DarvisError { throw error }
            throw DarvisError.transport("로컬 모델 연결 실패 · \(MachineRegistry.name(for: .localModel)) MLX 실행 확인 · Codex 전환 없음")
        }
    }

    public func complete(model: String, system: String, input: String, maxTokens: Int) async throws -> String {
        let session = ResearchHTTP.session(timeout: 240)
        var request = URLRequest(url: try endpoint("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "messages": [["role": "system", "content": system], ["role": "user", "content": input]],
            "stream": true, "temperature": 0, "max_tokens": maxTokens,
            "chat_template_kwargs": ["enable_thinking": false]
        ])
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request, delegate: ResearchHTTPPolicy())
            try ResearchHTTP.check(response)
            guard response.mimeType == "text/event-stream" else { throw invalidOutput }
            var line = Data(), count = 0, output = ""
            var stopped = false, done = false
            for try await byte in bytes {
                try Task.checkCancellation()
                count += 1
                guard count <= 1_000_000, line.count <= 16_000 else { throw invalidOutput }
                if byte != 10 { line.append(byte); continue }
                guard let raw = String(data: line, encoding: .utf8) else { throw invalidOutput }
                line.removeAll(keepingCapacity: true)
                try LocalSSE.apply(raw, output: &output, stopped: &stopped, done: &done)
                if done { break }
            }
            try Task.checkCancellation()
            if !done { try LocalSSE.finish(line, output: &output, stopped: &stopped, done: &done) }
            guard done, stopped, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalidOutput }
            return output
        } catch {
            try Task.checkCancellation()
            if let error = error as? DarvisError { throw error }
            throw DarvisError.transport("로컬 모델 답 받기 실패 · 상태 확인 뒤 다시")
        }
    }
    private var invalidOutput: DarvisError { LocalSSE.invalidOutput }
}

package enum LocalSSE {
    package static let invalidOutput: DarvisError = .unsupported("로컬 모델의 답변이 불완전하거나 지원하지 않는 형식이에요. 조건을 간단히 적어 다시 요청해 주세요.")

    package static func apply(_ rawLine: String, output: inout String, stopped: inout Bool, done: inout Bool) throws {
        let line = rawLine.trimmingCharacters(in: .newlines)
        guard line.hasPrefix("data:") else { return }
        let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { done = true; return }
        let packet: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { throw invalidOutput }
            packet = object
        } catch let error as DarvisError {
            throw error
        } catch {
            throw invalidOutput
        }
        guard packet["error"] == nil || packet["error"] is NSNull,
              let choices = packet["choices"] as? [[String: Any]], choices.count <= 1 else { throw invalidOutput }
        guard let choice = choices.first else { return }
        let delta = choice["delta"] as? [String: Any] ?? [:]
        guard delta["tool_calls"] == nil || delta["tool_calls"] is NSNull,
              delta["function_call"] == nil || delta["function_call"] is NSNull else { throw invalidOutput }
        if let text = delta["content"] as? String {
            guard !stopped, output.utf8.count + text.utf8.count <= 32_000 else { throw invalidOutput }
            output += text
        }
        if let reason = choice["finish_reason"] as? String {
            guard reason == "stop" else { throw invalidOutput }
            stopped = true
        }
    }

    package static func finish(_ leftover: Data, output: inout String, stopped: inout Bool, done: inout Bool) throws {
        guard let raw = String(data: leftover, encoding: .utf8) else { throw invalidOutput }
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if stopped { done = true }
            return
        }
        let rawLine = raw.trimmingCharacters(in: .newlines)
        guard rawLine.hasPrefix("data:") else { throw invalidOutput }
        try apply(rawLine, output: &output, stopped: &stopped, done: &done)
        if stopped { done = true }
    }
}

enum ResearchHTTP {
    static let refused = "검색 또는 로컬 모델 서버가 요청을 처리하지 못했어요. 잠시 후 다시 요청해 주세요."

    static func session(timeout: TimeInterval) -> URLSession {
        ResearchSessions.shared.bytesSession(timeout: timeout)
    }
    static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw DarvisError.transport(refused)
        }
    }
    static func data(_ request: URLRequest, limit: Int, timeout: TimeInterval) async throws -> Data {
        try await ResearchSessions.shared.data(request, limit: limit, timeout: timeout)
    }
}

final class LocalModelIDs: @unchecked Sendable {
    static let shared = LocalModelIDs()
    private let lock = NSLock()
    private var ids: [Int: String] = [:]

    func get(_ port: Int) -> String? { lock.withLock { ids[port] } }
    func store(_ id: String, port: Int) { lock.withLock { ids[port] = id } }
    func clear(_ port: Int) { lock.withLock { ids[port] = nil } }
}

final class ResearchSessions: ResearchHTTPPolicy, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ResearchSessions()
    private let lock = NSLock()
    private var byteSessions: [TimeInterval: URLSession] = [:]
    private var dataSessions: [TimeInterval: URLSession] = [:]
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var boxes: [ObjectIdentifier: Box] = [:]

    private final class Box {
        let limit: Int
        var buffer = Data()
        var status: Int?
        var overLimit = false
        var finished: Held?
        var continuation: CheckedContinuation<Held, Never>?
        init(limit: Int) { self.limit = limit }
    }

    private final class Held: @unchecked Sendable {
        enum Payload { case data(Data), failure(Error) }
        let payload: Payload
        init(_ payload: Payload) { self.payload = payload }
    }

    private struct Resume {
        let continuation: CheckedContinuation<Held, Never>
        let held: Held
    }

    func bytesSession(timeout: TimeInterval) -> URLSession {
        if let existing = lock.withLock({ byteSessions[timeout] }) { return existing }
        let made = Self.make(timeout: timeout, delegate: nil)
        let kept = lock.withLock { () -> URLSession in
            if let existing = byteSessions[timeout] { return existing }
            byteSessions[timeout] = made
            return made
        }
        if kept !== made { made.invalidateAndCancel() }
        return kept
    }

    func data(_ request: URLRequest, limit: Int, timeout: TimeInterval) async throws -> Data {
        let session = dataSession(timeout: timeout)
        try Task.checkCancellation()
        let task = session.dataTask(with: request)
        let key = ObjectIdentifier(task)
        lock.withLock {
            boxes[key] = Box(limit: limit)
            tasks[key] = task
        }
        start(key)
        let held = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Held, Never>) in
                let early = self.lock.withLock { () -> Held? in
                    guard let box = self.boxes[key] else { return Held(.failure(DarvisError.invalidRequest)) }
                    if let finished = box.finished {
                        self.boxes[key] = nil
                        self.tasks[key] = nil
                        return finished
                    }
                    box.continuation = continuation
                    return nil
                }
                if let early { continuation.resume(returning: early) }
            }
        } onCancel: { [weak self] in
            self?.cancel(key)
        }
        switch held.payload {
        case .data(let data): return data
        case .failure(let error): throw error
        }
    }

    private func dataSession(timeout: TimeInterval) -> URLSession {
        if let existing = lock.withLock({ dataSessions[timeout] }) { return existing }
        let made = Self.make(timeout: timeout, delegate: self)
        let kept = lock.withLock { () -> URLSession in
            if let existing = dataSessions[timeout] { return existing }
            dataSessions[timeout] = made
            return made
        }
        if kept !== made { made.invalidateAndCancel() }
        return kept
    }

    private static func make(timeout: TimeInterval, delegate: URLSessionDelegate?) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = min(timeout, 90)
        config.timeoutIntervalForResource = timeout
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    private func start(_ key: ObjectIdentifier) {
        let task = lock.withLock { tasks[key] }
        task?.resume()
    }

    private func cancel(_ key: ObjectIdentifier) {
        let task = lock.withLock { tasks[key] }
        task?.cancel()
    }

    private static func payload(_ box: Box, error: Error?) -> Held.Payload {
        if let status = box.status, !(200...299).contains(status) {
            return .failure(DarvisError.transport(ResearchHTTP.refused))
        }
        if box.overLimit { return .failure(DarvisError.invalidRequest) }
        if let error {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                return .failure(CancellationError())
            }
            return .failure(error)
        }
        guard box.status != nil else { return .failure(DarvisError.transport(ResearchHTTP.refused)) }
        return .data(box.buffer)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let key = ObjectIdentifier(dataTask)
        let disposition: URLSession.ResponseDisposition = lock.withLock { () -> URLSession.ResponseDisposition in
            guard let box = boxes[key] else { return .cancel }
            let http = response as? HTTPURLResponse
            box.status = http?.statusCode
            if let code = http?.statusCode, !(200...299).contains(code) { return .allow }
            let expected = response.expectedContentLength
            if expected >= 0, expected > Int64(box.limit) {
                box.overLimit = true
                return .cancel
            }
            return .allow
        }
        completionHandler(disposition)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let key = ObjectIdentifier(dataTask)
        let cancelTask = lock.withLock { () -> Bool in
            guard let box = boxes[key], !box.overLimit else { return false }
            if let status = box.status, !(200...299).contains(status) { return false }
            let (sum, overflow) = box.buffer.count.addingReportingOverflow(data.count)
            if overflow || sum > box.limit {
                box.overLimit = true
                return true
            }
            box.buffer.append(data)
            return false
        }
        if cancelTask { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let key = ObjectIdentifier(task)
        let resume = lock.withLock { () -> Resume? in
            guard let box = boxes[key] else { return nil }
            let held = Held(Self.payload(box, error: error))
            guard let continuation = box.continuation else {
                box.finished = held
                return nil
            }
            box.continuation = nil
            boxes[key] = nil
            tasks[key] = nil
            return Resume(continuation: continuation, held: held)
        }
        if let resume { resume.continuation.resume(returning: resume.held) }
    }
}

class ResearchHTTPPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
