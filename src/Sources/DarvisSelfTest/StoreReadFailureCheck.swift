import Foundation
import Darwin
import DarvisCore
import DarvisHost

func storeReadFailureCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("store-read-failure-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var failures: [String] = []
    func check(_ value: Bool, _ label: String) {
        print("\(value ? "PASS" : "FAIL"): \(label)"); fflush(stdout)
        if !value { failures.append(label) }
    }
    func folder(_ name: String, _ file: String, seed: String? = nil) throws -> (URL, URL) {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(file)
        if let seed { try Data(seed.utf8).write(to: url) }
        return (directory, url)
    }
    func blocked<T>(_ directory: URL, _ load: () -> T) throws -> T {
        chmod(directory.path, 0o000)
        defer { chmod(directory.path, 0o700) }
        guard (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) == nil else {
            throw CheckError.failed("this process can still read a mode-000 folder (root?): the blocked-folder cases cannot run")
        }
        return load()
    }
    func dangling(_ name: String, _ file: String) throws -> (URL, URL, String) {
        let (directory, url) = try folder(name, file)
        let target = directory.appendingPathComponent("gone-\(file)").path
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        return (directory, url, target)
    }
    func linkKept(_ url: URL, _ target: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == target
    }
    func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    do {
        let (directory, file) = try folder("routines-blocked", "routines.json", seed: "{ \"routines\" : [], \"runs\" : [] }\n")
        let before = bytes(file)
        let store = try blocked(directory) { RoutineStore(directory: directory) }
        check(await store.health() == .damaged, "routines: a blocked folder opens damaged")
        check((try? await store.apply { _ in }) == nil, "routines: a change is refused after the folder reads again")
        check(bytes(file) == before, "routines: the blocked file keeps its bytes")
    }
    do {
        let (directory, file) = try folder("routines-missing", "routines.json")
        let store = RoutineStore(directory: directory)
        check(await store.health() == .ok, "routines: no file opens empty and healthy")
        check((try? await store.apply { _ in }) != nil && bytes(file) != nil, "routines: the first change writes the file")
    }
    do {
        let (directory, file, target) = try dangling("routines-link", "routines.json")
        let store = RoutineStore(directory: directory)
        check(await store.health() != .ok, "routines: a dangling symlink is not missing")
        check((try? await store.apply { _ in }) == nil && linkKept(file, target), "routines: a dangling symlink refuses and stays")
    }

    do {
        let (directory, file) = try folder("waits-blocked", "waits.json", seed: "{ \"waits\" : [] }\n")
        let before = bytes(file)
        let store = try blocked(directory) { AgentWaitStore(directory: directory) }
        check(await store.health() == .damaged, "waits: a blocked folder opens damaged")
        check((try? await store.apply { _ in }) == nil, "waits: a change is refused after the folder reads again")
        check(bytes(file) == before, "waits: the blocked file keeps its bytes")
    }
    do {
        let (directory, file) = try folder("waits-missing", "waits.json")
        let store = AgentWaitStore(directory: directory)
        check(await store.health() == .ok, "waits: no file opens empty and healthy")
        check((try? await store.apply { _ in }) != nil && bytes(file) != nil, "waits: the first change writes the file")
    }
    do {
        let (directory, file, target) = try dangling("waits-link", "waits.json")
        let store = AgentWaitStore(directory: directory)
        check(await store.health() != .ok, "waits: a dangling symlink is not missing")
        check((try? await store.apply { _ in }) == nil && linkKept(file, target), "waits: a dangling symlink refuses and stays")
    }

    do {
        let (directory, file) = try folder("memory-blocked", "memory.json", seed: "{ \"version\" : 3, \"facts\" : [] }\n")
        let before = bytes(file)
        let memory = try blocked(directory) { ConversationMemory(directory: directory) }
        check((try? await memory.remember("고양이 이름은 나비")) == nil, "memory: remember is refused after the folder reads again")
        check(bytes(file) == before, "memory: the blocked file keeps its bytes")
    }
    do {
        let (directory, file) = try folder("memory-missing", "memory.json")
        let memory = ConversationMemory(directory: directory)
        check(await memory.snapshot().facts.isEmpty, "memory: no file opens empty")
        check((try? await memory.remember("고양이 이름은 나비")) != nil && bytes(file) != nil, "memory: the first remember writes the file")
    }
    do {
        let (directory, file, target) = try dangling("memory-link", "memory.json")
        let memory = ConversationMemory(directory: directory)
        check((try? await memory.remember("고양이 이름은 나비")) == nil && linkKept(file, target), "memory: a dangling symlink refuses and stays")
    }

    let board = LivePageBoard(transport: { _ in throw URLError(.notConnectedToInternet) })
    func note(_ store: LivePageStore) -> Bool { (try? store.openNote(title: "점검", markdown: "메모", byDarvis: false)) != nil }
    do {
        let (directory, file) = try folder("pages-blocked", LivePageStore.fileName, seed: "{ \"version\" : 1, \"pages\" : [], \"personalRecall\" : 0 }\n")
        let before = bytes(file)
        let store = try blocked(directory) { LivePageStore(directory: directory, board: board, memory: nil) }
        check(store.isDamaged, "pages: a blocked folder opens damaged")
        check(!note(store), "pages: a new note is refused after the folder reads again")
        check(bytes(file) == before, "pages: the blocked file keeps its bytes")
    }
    do {
        let (directory, file) = try folder("pages-missing", LivePageStore.fileName)
        let store = LivePageStore(directory: directory, board: board, memory: nil)
        check(!store.isDamaged && store.pages().isEmpty, "pages: no file opens empty and healthy")
        check(note(store) && bytes(file) != nil, "pages: the first note writes the file")
    }
    do {
        let (directory, file, target) = try dangling("pages-link", LivePageStore.fileName)
        let store = LivePageStore(directory: directory, board: board, memory: nil)
        check(store.isDamaged && !note(store) && linkKept(file, target), "pages: a dangling symlink refuses and stays")
    }

    guard failures.isEmpty else { throw CheckError.failed("store read failure: \(failures.count) failed: \(failures.joined(separator: "; "))") }
    print("PASS: store read failure (4 stores: blocked folder, missing file, dangling symlink)")
}
