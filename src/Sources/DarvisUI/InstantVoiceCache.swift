import Foundation
import DarvisCore

@MainActor
package final class InstantVoiceCache {
    package static let shared = InstantVoiceCache()

    package static let defaultMaxEntries = 64
    package static let defaultMaxBytes = 16 * 1024 * 1024
    package static let maxClipBytes = 512 * 1024

    private struct Key: Hashable {
        let voice: String
        let text: String
    }

    private let maxEntries: Int
    private let maxBytes: Int
    private var entries: [Key: Data] = [:]
    private var order: [Key] = []
    package private(set) var totalBytes: Int = 0

    package init(maxEntries: Int = defaultMaxEntries, maxBytes: Int = defaultMaxBytes) {
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(4_096, maxBytes)
    }

    package var count: Int { entries.count }

    package static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func isCacheable(_ text: String) -> Bool {
        let trimmed = normalized(text)
        guard !trimmed.isEmpty else { return false }
        return Acknowledgement.isStandardCue(trimmed) || trimmed.count <= 28
    }

    package func audio(for text: String, voiceKey: String) -> Data? {
        let key = Key(voice: voiceKey, text: Self.normalized(text))
        guard let data = entries[key] else { return nil }
        touch(key)
        return data
    }

    package func store(_ pcm: Data, for text: String, voiceKey: String) {
        let trimmed = Self.normalized(text)
        guard !trimmed.isEmpty, !pcm.isEmpty, pcm.count % 2 == 0, pcm.count <= Self.maxClipBytes else { return }
        let key = Key(voice: voiceKey, text: trimmed)
        if let existing = entries[key] {
            totalBytes -= existing.count
        }
        entries[key] = pcm
        totalBytes += pcm.count
        touch(key)
        evictIfNeeded()
    }

    package func clear(voiceKey: String? = nil) {
        guard let voiceKey else {
            entries.removeAll()
            order.removeAll()
            totalBytes = 0
            return
        }
        for key in order where key.voice == voiceKey {
            if let data = entries.removeValue(forKey: key) {
                totalBytes -= data.count
            }
        }
        order.removeAll { $0.voice == voiceKey }
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func evictIfNeeded() {
        while (entries.count > maxEntries || totalBytes > maxBytes), let oldest = order.first {
            order.removeFirst()
            if let removed = entries.removeValue(forKey: oldest) {
                totalBytes -= removed.count
            }
        }
    }
}

@MainActor
package final class CachingSpeechGenerator: QwenSpeechGenerating {
    private let inner: any QwenSpeechGenerating
    private let cache: InstantVoiceCache
    private let voiceKey: () -> String
    private let chunkBytes: Int
    private var activeID = UUID()
    private var prewarmTask: Task<Void, Never>?
    private var liveRequestActive = false

    package init(inner: any QwenSpeechGenerating,
                 cache: InstantVoiceCache? = nil,
                 voiceKey: @escaping () -> String,
                 chunkBytes: Int = 2_400) {
        self.inner = inner
        self.cache = cache ?? .shared
        self.voiceKey = voiceKey
        self.chunkBytes = max(2, chunkBytes - (chunkBytes % 2))
    }

    package func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        cancel()
        let id = UUID()
        activeID = id
        let key = voiceKey()
        if let cached = cache.audio(for: text, voiceKey: key) {
            var offset = 0
            while offset < cached.count {
                guard activeID == id else { return }
                let end = min(offset + chunkBytes, cached.count)
                onChunk(cached.subdata(in: offset..<end))
                offset = end
            }
            guard activeID == id else { return }
            completion(.success(()))
            return
        }

        let shouldCache = InstantVoiceCache.isCacheable(text)
        var captured = shouldCache ? Data() : Data()
        liveRequestActive = true
        inner.generate(text, onChunk: { [weak self] chunk in
            guard let self, self.activeID == id else { return }
            if shouldCache, captured.count + chunk.count <= InstantVoiceCache.maxClipBytes {
                captured.append(chunk)
            }
            onChunk(chunk)
        }, completion: { [weak self] result in
            guard let self, self.activeID == id else { return }
            self.liveRequestActive = false
            if case .success = result, shouldCache, !captured.isEmpty {
                self.cache.store(captured, for: text, voiceKey: key)
            }
            completion(result)
        })
    }

    package func cancel() {
        activeID = UUID()
        liveRequestActive = false
        inner.cancel()
    }

    package func release() {
        activeID = UUID()
        liveRequestActive = false
        inner.release()
    }

    package func prewarm(texts: [String],
                         isBusy: @escaping @MainActor () -> Bool = { false },
                         fetcher: @escaping @MainActor (String) async -> Data?) {
        prewarmTask?.cancel()
        prewarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            for text in texts {
                guard !Task.isCancelled, let self else { return }
                let key = self.voiceKey()
                if self.cache.audio(for: text, voiceKey: key) != nil { continue }
                while self.liveRequestActive || isBusy() {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                }
                guard let pcm = await fetcher(text), !pcm.isEmpty else {
                    return
                }
                guard !Task.isCancelled else { return }
                if self.voiceKey() == key {
                    self.cache.store(pcm, for: text, voiceKey: key)
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    package func cancelPrewarm() {
        prewarmTask?.cancel()
        prewarmTask = nil
    }
}
