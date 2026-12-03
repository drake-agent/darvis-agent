import Foundation

@MainActor public final class SpokenSentences {
    private var listeners: [(name: String, heard: (String) -> Void)] = []

    public func listen(_ name: String, _ heard: @escaping (String) -> Void) {
        stopListening(name)
        listeners.append((name, heard))
    }

    public func stopListening(_ name: String) {
        listeners.removeAll { $0.name == name }
    }

    func send(_ sentence: String) {
        for listener in listeners { listener.heard(sentence) }
    }
}
