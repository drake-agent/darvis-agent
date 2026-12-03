import Foundation
import Observation
import DarvisCore

@MainActor @Observable public final class HaloPlugins {
    public struct Shown: Equatable, Sendable {
        public let id: String, name: String, version: Int
        public let bundle: HaloBundle
        public var state: String
    }

    public struct Item: Equatable, Sendable {
        public let id: String, name: String, version: Int, on: Bool
    }

    public private(set) var shown: Shown?
    public private(set) var building = false

    @ObservationIgnored private let store: HaloPluginStore
    @ObservationIgnored private let writer: HaloPluginBuilder.Writer
    @ObservationIgnored private let say: @MainActor (String) -> Void
    @ObservationIgnored private var index = HaloPluginIndex()
    @ObservationIgnored private var applied = 0
    @ObservationIgnored private var work: [Task<Void, Never>] = []
    @ObservationIgnored public var now: @Sendable () -> Date = { Date() }
    @ObservationIgnored public var buildTimeout: TimeInterval = HaloPluginBuilder.timeout

    public init(store: HaloPluginStore, writer: @escaping HaloPluginBuilder.Writer, say: @escaping @MainActor (String) -> Void) {
        self.store = store; self.writer = writer; self.say = say
    }

    public func loadNow() {
        if store.setAside { say("플러그인 목록 파일을 못 읽어 옆으로 옮겼어요 · 지금은 보이는 플러그인 없음") }
        if store.unreadable { say(HaloPluginStore.unreadableLine) }
        apply(store.loaded, revision: 0)
    }

    public func list() -> [Item] {
        index.plugins.map { Item(id: $0.key, name: $0.value.name, version: $0.value.current, on: $0.value.on) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    @discardableResult public func handle(_ text: String) -> Bool {
        let plugins = index.plugins.map { HaloPluginIntent.Plugin(id: $0.key, name: $0.value.name) }
        let recent = index.lastAt.map { now().timeIntervalSince($0) < HaloPluginIntent.recentWindow } ?? false
        guard let intent = HaloPluginIntent.parse(text, plugins: plugins, last: index.last, recent: recent) else { return false }
        switch intent {
        case .list, .polish, .unclear: break
        case .build, .fix, .on, .off, .revert: if store.unreadable { say(HaloPluginStore.unreadableLine); return true }
        }
        switch intent {
        case .polish: say("있는 화면 다듬기는 Dasks 카드로 해요")
        case .unclear(let why): say(why)
        case .list:
            let items = list()
            say(items.isEmpty ? "아직 지은 플러그인이 없어요"
                : "플러그인 \(items.count)개 · " + items.map { "\($0.name) v\($0.version) \($0.on ? "켜짐" : "꺼짐")" }.joined(separator: " · "))
        case .build(let words): build(words, target: nil)
        case .fix(let id, let words): build(words, target: id)
        case .on(let id):
            guard let entry = index.plugins[id] else { return true }
            guard entry.slots.contains("composer") else { say("\(entry.name) · 사이드바 전용이라 노치에 켤 수 없어요"); return true }
            track { [self] in
                do { let change = try await store.setOn(id, true); apply(change); say("\(entry.name) · 노치에 켰어요") }
                catch { say(Self.line(error)) }
            }
        case .off(let id):
            guard let entry = index.plugins[id] else { return true }
            track { [self] in
                do { let change = try await store.setOn(id, false); apply(change); say("\(entry.name) · 노치에서 껐어요") }
                catch { say(Self.line(error)) }
            }
        case .revert:
            track { [self] in
                do {
                    let result = try await store.revert(now: now())
                    apply(result.change)
                    let name = result.change.index.plugins[result.change.id]?.name ?? result.change.id
                    say("\(name) · v\(result.from)에서 v\(result.to)로 되돌렸어요")
                } catch { say(Self.line(error)) }
            }
        }
        return true
    }

    public func setState(id: String, patch: Any) async -> Bool {
        nonisolated(unsafe) let patch = patch
        guard let result = await store.setState(id, patch: patch) else { return false }
        apply(result.index, revision: result.revision)
        return true
    }

    public func boardFailed(name: String, _ text: String) {
        say("\(name) · 화면이 멈춰 껐어요 (\(text)) · 저장된 버전과 값은 그대로")
    }

    public func settle() async {
        while !work.isEmpty { await work.removeFirst().value }
    }

    private func build(_ words: String, target: String?) {
        guard !SecretText.containsCredentials(words) else { say("비밀번호나 인증키로 보이는 말이 있어 플러그인을 짓지 않아요"); return }
        guard !building else { say("플러그인 하나를 짓는 중이에요"); return }
        let entry = target.flatMap { index.plugins[$0] }
        building = true
        say(entry.map { "\($0.name) · 다음 버전을 짓기 시작해요" } ?? "플러그인을 짓기 시작해요")
        track { [self] in
            defer { building = false }
            let started = ContinuousClock.now
            do {
                var pin: HaloPluginCheck.Pin?
                var base: HaloBundle?
                if let target, let entry {
                    pin = HaloPluginCheck.Pin(id: target, base: entry.current, version: await store.nextVersion(target))
                    base = try await store.bundle(target, entry.current)
                }
                let answer: String
                do { answer = try await writer(HaloPluginBuilder.system, HaloPluginBuilder.input(words: words, base: base, pin: pin)) }
                catch { throw (ContinuousClock.now - started).inSeconds >= buildTimeout - 1 ? HaloRefusal.timedOut : error }
                let bundle = try HaloPluginCheck.answer(answer, pin: pin)
                let change = try await store.commit(bundle, base: pin?.base, now: now())
                apply(change)
                say(doneLine(bundle, change: change, new: pin == nil))
            } catch {
                say("플러그인 저장 안 함 — " + Self.line(error))
            }
        }
    }

    private func doneLine(_ bundle: HaloBundle, change: HaloPluginStore.Change, new: Bool) -> String {
        let name = bundle.manifest.name, version = bundle.manifest.version
        let entry = change.index.plugins[change.id]
        guard bundle.manifest.slots.contains("composer") else {
            return entry?.on == true ? "\(name) v\(version) 저장 · 입력창 자리가 없어 노치에서 숨겼어요"
                : "\(name) v\(version) 저장 · 사이드바 전용이라 노치에는 안 보여요"
        }
        if new { return "\(name) 플러그인을 지었어요 · 노치에 켰어요" }
        return "\(name) v\(version) 저장 · " + (entry?.on == true ? "노치에 보여요" : "꺼진 채로 둬요")
    }

    private func apply(_ change: HaloPluginStore.Change) { apply(change.index, revision: change.revision) }

    private func apply(_ next: HaloPluginIndex, revision: Int) {
        guard revision >= applied else { return }
        applied = revision
        index = next
        guard let (id, entry) = next.plugins.first(where: { $0.value.on && $0.value.slots.contains("composer") }) else {
            shown = nil; return
        }
        if var current = shown, current.id == id, current.version == entry.current {
            if current.state != entry.state { current.state = entry.state; shown = current }
            return
        }
        do {
            let bundle = try HaloPluginCheck.load(store.directory.appendingPathComponent("\(id)/\(entry.current)", isDirectory: true))
            shown = Shown(id: id, name: entry.name, version: entry.current, bundle: bundle, state: entry.state)
        } catch {
            shown = nil
            say("\(entry.name) v\(entry.current) · 저장된 파일을 읽지 못해 노치에 안 보여요")
        }
    }

    private func track(_ body: @escaping @MainActor () async -> Void) {
        work.append(Task { @MainActor in await body() })
    }

    static func line(_ error: Error) -> String {
        switch error {
        case let refusal as HaloRefusal: refusal.reason
        case ClaudeConversation.Failure.beforeStart(let text), ClaudeConversation.Failure.failed(let text): text
        default: error.localizedDescription
        }
    }
}
