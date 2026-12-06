import Foundation
import DarvisCore

public actor CortexRouterClient {
    public static let shared = CortexRouterClient()

    private let session: URLSession
    private let defaults: UserDefaults
    private var downUntil = Deadline(after: .zero)
    private let cooldownSeconds: TimeInterval

    public init(defaults: UserDefaults = .standard, cooldownSeconds: TimeInterval = 15) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 1.8
        config.timeoutIntervalForResource = 3.0
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
        self.defaults = defaults
        self.cooldownSeconds = cooldownSeconds
    }

    public func route(prompt: String, hasImages: Bool = false, activeJobs: [String] = []) async -> AutoModelRoute? {
        if let fast = AutoModelRouter.fastPick(prompt, hasImages: hasImages) {
            return fast
        }
        guard CortexConfig.autoRouteEnabled(defaults),
              downUntil.expired,
              let base = CortexConfig.baseURL(defaults: defaults),
              !SecretText.containsCredentials(prompt) else {
            return nil
        }
        var request = URLRequest(url: base.appendingPathComponent("v1/route"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["prompt": prompt, "has_images": hasImages]
        if !activeJobs.isEmpty { payload["active_jobs"] = activeJobs }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                noteFailure()
                return nil
            }
            return AutoModelRouter.parse(data)
        } catch {
            noteFailure()
            return nil
        }
    }

    public func frontDesk(system: String, prompt: String) async throws -> String? {
        guard downUntil.expired,
              let base = CortexConfig.baseURL(defaults: defaults),
              !SecretText.containsCredentials(prompt) else {
            return nil
        }
        var request = URLRequest(url: base.appendingPathComponent("v1/frontdesk"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["system": system, "prompt": prompt, "max_tokens": 160]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = obj["text"] as? String, !text.isEmpty else {
                noteFailure()
                return nil
            }
            return text
        } catch {
            noteFailure()
            return nil
        }
    }

    public nonisolated func frontDeskWriter(fallback: OneShotWriter?) -> OneShotWriter {
        { [self] system, input in
            if let fast = try? await self.frontDesk(system: system, prompt: input) {
                return fast
            }
            guard let fallback else { throw DarvisError.unsupported("Cortex와 대체 모델 모두 사용 불가") }
            return try await fallback(system, input)
        }
    }

    private func noteFailure() {
        downUntil = Deadline(seconds: cooldownSeconds)
    }

    public func resetCooldown() {
        downUntil = Deadline(after: .zero)
    }

    public func synthesize(prompt: String, answers: [(worker: CortexWorker, text: String)], voice: Bool) async -> String? {
        guard !answers.isEmpty,
              downUntil.expired,
              let base = CortexConfig.baseURL(defaults: defaults),
              !SecretText.containsCredentials(prompt) else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("v1/synthesize"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8.0
        let items: [[String: String]] = answers.map { ["worker": $0.worker.title, "text": String($0.text.prefix(4_000))] }
        let payload: [String: Any] = ["prompt": prompt, "answers": items, "voice": voice]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = obj["text"] as? String, !text.isEmpty else { return nil }
            return text
        } catch {
            return nil
        }
    }

    public func prefill(partial: String) async {
        let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4,
              downUntil.expired,
              let base = CortexConfig.baseURL(defaults: defaults),
              !SecretText.containsCredentials(trimmed) else { return }
        var request = URLRequest(url: base.appendingPathComponent("v1/prefill"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 0.8
        guard let body = try? JSONSerialization.data(withJSONObject: ["partial": trimmed]) else { return }
        request.httpBody = body
        _ = try? await session.data(for: request)
    }

    public func pushAmbient(topic: String, event: String) async {
        let trimmed = event.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              downUntil.expired,
              let base = CortexConfig.baseURL(defaults: defaults),
              !SecretText.containsCredentials(trimmed) else { return }
        var request = URLRequest(url: base.appendingPathComponent("v1/ambient/push"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 2.0
        guard let body = try? JSONSerialization.data(withJSONObject: ["topic": topic, "event": String(trimmed.prefix(2_000))]) else { return }
        request.httpBody = body
        _ = try? await session.data(for: request)
    }

    public func queryAmbient(prompt: String) async -> CortexAmbientBrief? {
        guard downUntil.expired,
              let base = CortexConfig.baseURL(defaults: defaults),
              !SecretText.containsCredentials(prompt) else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("v1/ambient/query"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 0.45
        guard let body = try? JSONSerialization.data(withJSONObject: ["prompt": prompt]) else { return nil }
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let wrapper = try JSONDecoder().decode(AmbientQueryResponse.self, from: data)
            return wrapper.hit ? wrapper.brief : nil
        } catch {
            return nil
        }
    }
}

private struct AmbientQueryResponse: Decodable {
    let hit: Bool
    let brief: CortexAmbientBrief?
}
