import Foundation
import DarvisCore

public struct HaloPluginIndex: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var slots: [String]
        public var current: Int
        public var named: [Int]
        public var on: Bool
        public var state: String
    }
    public var plugins: [String: Entry] = [:]
    public var last: String?
    public var lastAt: Date?

    public init() {}

    public static func decode(_ data: Data) throws -> HaloPluginIndex {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], object["format"] as? Int == 1,
              let plugins = object["plugins"] as? [String: Any] else { throw HaloRefusal.notJSON }
        var index = HaloPluginIndex()
        for (id, value) in plugins {
            guard let entry = value as? [String: Any], let name = entry["name"] as? String, let slots = entry["slots"] as? [String],
                  let current = entry["current"] as? Int, let named = entry["named"] as? [Int], named.contains(current),
                  let on = entry["on"] as? Bool, let state = entry["state"] as? [String: Any] else { throw HaloRefusal.notJSON }
            index.plugins[id] = Entry(name: name, slots: slots, current: current, named: named, on: on, state: try HaloState.text(state))
        }
        index.last = object["last"] as? String
        index.lastAt = (object["lastAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
        return index
    }

    public func encoded() throws -> Data {
        var plugins: [String: Any] = [:]
        for (id, entry) in self.plugins {
            plugins[id] = ["name": entry.name, "slots": entry.slots, "current": entry.current, "named": entry.named.sorted(),
                           "on": entry.on, "state": HaloState.object(entry.state)]
        }
        var object: [String: Any] = ["format": 1, "plugins": plugins]
        if let last { object["last"] = last }
        if let lastAt { object["lastAt"] = lastAt.timeIntervalSince1970 }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
    }
}

public enum HaloState {
    public static let limit = 64 * 1024

    public static func text(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    public static func object(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
    }

    public static func merged(_ state: String, patch: Any) -> String? {
        guard let patch = patch as? [String: Any], JSONSerialization.isValidJSONObject(patch) else { return nil }
        var object = self.object(state)
        for (key, value) in patch { object[key] = value }
        guard let text = try? text(object), text.utf8.count <= limit else { return nil }
        return text
    }
}

public actor HaloPluginStore {
    public typealias IndexWriter = @Sendable (Data, URL) throws -> Void
    public nonisolated let directory: URL
    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private let writeIndex: IndexWriter
    private var index: HaloPluginIndex
    private var revision = 0
    public nonisolated let loaded: HaloPluginIndex
    public nonisolated let setAside: Bool
    public nonisolated let unreadable: Bool
    public static let unreadableLine = "플러그인 목록 파일을 읽지 못해 아무것도 바꾸지 않아요 · 파일은 그대로 둬요"

    public init(directory: URL, writeIndex: @escaping IndexWriter = {
        try ProtectedFile.replace($1, with: $0, protectionClass: ProtectedFile.untilFirstUnlock)
    }) {
        self.directory = directory; self.writeIndex = writeIndex
        let opened = Self.open(directory)
        index = opened.index; loaded = opened.index; setAside = opened.setAside; unreadable = opened.unreadable
    }

    public struct Change: Sendable {
        public let index: HaloPluginIndex
        public let id: String
        public let revision: Int
    }

    private static func open(_ directory: URL) -> (index: HaloPluginIndex, setAside: Bool, unreadable: Bool) {
        let url = directory.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data: Data
        switch StoreFileRead.read(url) {
        case .missing: return (HaloPluginIndex(), false, false)
        case .unreadable: return (HaloPluginIndex(), false, true)
        case .read(let bytes): data = bytes
        }
        if let decoded = try? HaloPluginIndex.decode(data) { return (decoded, false, false) }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withYear, .withMonth, .withDay, .withTime])
        var aside = directory.appendingPathComponent("index.corrupt-\(stamp).json")
        var attempt = 1
        while FileManager.default.fileExists(atPath: aside.path) {
            attempt += 1; aside = directory.appendingPathComponent("index.corrupt-\(stamp)-\(attempt).json")
        }
        do { try FileManager.default.moveItem(at: url, to: aside) } catch { return (HaloPluginIndex(), false, true) }
        return (HaloPluginIndex(), true, false)
    }

    public func current() -> HaloPluginIndex { index }

    public func nextVersion(_ id: String) -> Int {
        let folders = ((try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent(id).path)) ?? []).compactMap(Int.init)
        return ((folders + (index.plugins[id]?.named ?? [])).max() ?? 0) + 1
    }

    public func bundle(_ id: String, _ version: Int) throws -> HaloBundle {
        let bundle = try HaloPluginCheck.load(directory.appendingPathComponent("\(id)/\(version)", isDirectory: true))
        guard bundle.manifest.id == id, bundle.manifest.version == version else { throw HaloRefusal.otherVersion }
        return bundle
    }

    public func commit(_ bundle: HaloBundle, base: Int?, now: Date = Date()) throws -> Change {
        try writable()
        let id = bundle.manifest.id, version = bundle.manifest.version
        let existing = index.plugins[id]
        if let base {
            guard let existing, existing.current == base else { throw HaloRefusal.baseMoved }
        } else if existing != nil { throw HaloRefusal.duplicateID }
        let plugin = directory.appendingPathComponent(id, isDirectory: true)
        if base == nil, FileManager.default.fileExists(atPath: plugin.path) {
            let aside = directory.appendingPathComponent(".aside", isDirectory: true)
            try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: plugin, to: aside.appendingPathComponent("\(id)-\(UUID().uuidString.lowercased())"))
        }
        let target = plugin.appendingPathComponent(String(version), isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw HaloRefusal.versionExists }
        let staging = directory.appendingPathComponent(".staging/\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for file in bundle.files { try file.data.write(to: staging.appendingPathComponent(file.name), options: [.atomic]) }
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: staging, to: target)
        var next = index
        let composer = bundle.manifest.slots.contains("composer")
        var entry = existing ?? .init(name: bundle.manifest.name, slots: bundle.manifest.slots, current: version, named: [],
                                      on: composer, state: "{}")
        entry.name = bundle.manifest.name; entry.slots = bundle.manifest.slots
        entry.current = version; entry.named = Array(Set(entry.named + [version])).sorted()
        next.plugins[id] = entry
        if entry.on, composer { turnOthersOff(&next, keeping: id) }
        next.last = id; next.lastAt = now
        try write(next)
        return Change(index: next, id: id, revision: revision)
    }

    public func revert(now: Date = Date()) throws -> (change: Change, from: Int, to: Int) {
        try writable()
        guard let id = index.last, var entry = index.plugins[id] else { throw HaloRefusal.said("되돌릴 플러그인이 없어요") }
        guard let lower = entry.named.filter({ $0 < entry.current }).max() else {
            throw HaloRefusal.said("\(entry.name): 가장 처음 버전(\(entry.current))이라 되돌릴 게 없어요")
        }
        let bundle = try self.bundle(id, lower)
        let from = entry.current
        entry.current = lower; entry.name = bundle.manifest.name; entry.slots = bundle.manifest.slots
        var next = index
        next.plugins[id] = entry
        if entry.on, entry.slots.contains("composer") { turnOthersOff(&next, keeping: id) }
        next.last = id; next.lastAt = now
        try write(next)
        return (Change(index: next, id: id, revision: revision), from, lower)
    }

    public func setOn(_ id: String, _ on: Bool) throws -> Change {
        try writable()
        guard var entry = index.plugins[id] else { throw HaloRefusal.said("그런 플러그인이 없어요") }
        entry.on = on
        var next = index
        next.plugins[id] = entry
        if on { turnOthersOff(&next, keeping: id) }
        try write(next)
        return Change(index: next, id: id, revision: revision)
    }

    public func setState(_ id: String, patch: Any) -> (index: HaloPluginIndex, revision: Int)? {
        guard var entry = index.plugins[id], let state = HaloState.merged(entry.state, patch: patch) else { return nil }
        entry.state = state
        var next = index
        next.plugins[id] = entry
        do { try write(next) } catch { return nil }
        return (next, revision)
    }

    private func turnOthersOff(_ next: inout HaloPluginIndex, keeping id: String) {
        for key in next.plugins.keys where key != id { next.plugins[key]?.on = false }
    }

    private func writable() throws {
        if unreadable { throw HaloRefusal.said(Self.unreadableLine) }
    }

    private func write(_ next: HaloPluginIndex) throws {
        try writable()
        do { try writeIndex(try next.encoded(), indexURL) } catch { throw HaloRefusal.storeFailed }
        index = next
        revision += 1
    }
}
