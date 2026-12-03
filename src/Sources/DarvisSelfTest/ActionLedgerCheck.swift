import Foundation
import DarvisCore

@MainActor
func actionLedgerCheck() async throws {
    try await actionLedgerBind()
    print("DARVIS_ACTION_LEDGER_OK")
}

private func snapshot(_ root: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    let base = root.resolvingSymlinksInPath().path
    guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return files }
    for case let url as URL in walk where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
        files[String(url.resolvingSymlinksInPath().path.dropFirst(base.count))] = try Data(contentsOf: url)
    }
    return files
}

@MainActor
private func actionLedgerBind() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("darvis-action-ledger-\(UUID())")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    var folders = 0
    func store() throws -> (CallJobRegistry, SwarmStore, URL) {
        folders += 1
        let folder = root.appendingPathComponent("s\(folders)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let owner = try SwarmStore(directory: folder)
        let registry = CallJobRegistry()
        try registry.attach(owner)
        return (registry, owner, folder)
    }
    func refused(_ registry: CallJobRegistry, _ folder: URL, _ id: String, _ label: String, _ call: () -> Bool) throws {
        let before = try snapshot(folder), job = registry.job(id)
        try require(!call(), "\(label) -> false")
        try require(registry.job(id)?.taskID == job?.taskID && registry.job(id)?.requestID == job?.requestID, "\(label): taskID/requestID unchanged in memory")
        let after = try snapshot(folder)
        try require(!before.isEmpty && after.keys.sorted() == before.keys.sorted() && after == before, "\(label): every store file keeps its name and bytes")
    }

    do {
        let (registry, _, folder) = try store()
        let job = registry.add(text: "합성 바인드 검사")
        _ = registry.handoff(for: job.id)
        let task = UUID(), request = UUID()
        try require(registry.bind(id: job.id, taskID: task, requestID: request, openingID: job.openingID), "bind a new pair -> true")
        try require(registry.bind(id: job.id, taskID: task, requestID: request, openingID: job.openingID), "the same pair again -> true")
        try require(registry.job(job.id)?.taskID == task && registry.job(job.id)?.requestID == request, "the pair is stored")
        try refused(registry, folder, job.id, "a second taskID in one opening") { registry.bind(id: job.id, taskID: UUID(), requestID: request) }
        try refused(registry, folder, job.id, "a second requestID in one opening") { registry.bind(id: job.id, taskID: task, requestID: UUID()) }
        try refused(registry, folder, job.id, "a second pair in one opening") { registry.bind(id: job.id, taskID: UUID(), requestID: UUID()) }
        try refused(registry, folder, job.id, "prepareRequest with a second requestID after bind") {
            registry.prepareRequest(id: job.id, openingID: job.openingID, requestID: UUID())
        }
        try require(registry.prepareRequest(id: job.id, openingID: job.openingID, requestID: request), "prepareRequest with the same requestID after bind -> true")
        try require(!registry.bind(id: "999", taskID: UUID(), requestID: UUID()), "missing job -> false")
        try require(registry.markCancelled(job.id), "fixture: the job is cancelled")
        try refused(registry, folder, job.id, "terminal (cancelled) job") { registry.bind(id: job.id, taskID: task, requestID: request) }
        print("PASS bind identity")
    }

    do {
        let (registry, _, folder) = try store()
        let job = registry.add(text: "합성 요청 검사")
        _ = registry.handoff(for: job.id)
        let r1 = UUID()
        try require(registry.prepareRequest(id: job.id, openingID: job.openingID, requestID: r1), "prepareRequest(r1) -> true")
        try require(registry.prepareRequest(id: job.id, openingID: job.openingID, requestID: r1), "prepareRequest(r1) again -> true")
        try refused(registry, folder, job.id, "prepareRequest with a second requestID before bind") {
            registry.prepareRequest(id: job.id, openingID: job.openingID, requestID: UUID())
        }
        try refused(registry, folder, job.id, "after prepareRequest(r1), bind with r2") { registry.bind(id: job.id, taskID: UUID(), requestID: UUID()) }
        let task = UUID()
        try require(registry.bind(id: job.id, taskID: task, requestID: r1, openingID: job.openingID), "after prepareRequest(r1), bind with r1 -> true")
        try require(!registry.prepareRequest(id: job.id, openingID: UUID(), requestID: r1), "prepareRequest with an old openingID -> false")

        registry.fail(job.id, "합성 실패")
        let oldOpening = job.openingID
        try require(registry.reopen(job.id) != nil, "fixture: the job reopens")
        let current = try registry.job(job.id).map(\.openingID) ?? { throw CheckError.failed("reopened job") }()
        try require(current != oldOpening, "fixture: a new opening")
        let fresh = UUID(), freshRequest = UUID()
        try refused(registry, folder, job.id, "after reopen, a never-seen pair with the old openingID") {
            registry.bind(id: job.id, taskID: fresh, requestID: freshRequest, openingID: oldOpening)
        }
        try require(!registry.prepareRequest(id: job.id, openingID: oldOpening, requestID: freshRequest), "after reopen, prepareRequest with the old openingID -> false")
        try require(registry.bind(id: job.id, taskID: fresh, requestID: freshRequest, openingID: current), "after reopen, the same pair with the current openingID -> true")
        print("PASS bind request and opening")
    }

    do {
        let (registry, _, folder) = try store()
        let job = registry.add(text: "합성 재시작 검사")
        _ = registry.handoff(for: job.id)
        let request = UUID()
        try require(registry.prepareRequest(id: job.id, openingID: job.openingID, requestID: request), "fixture: the request is prepared")
        registry.closePersistence()
        let next = CallJobRegistry()
        try next.attach(SwarmStore(directory: folder))
        let recovered = try next.job(job.id) ?? { throw CheckError.failed("the job comes back after restart") }()
        try require(recovered.interrupted && recovered.state == .failed, "fixture: restart recovers the job as interrupted+failed")
        try refused(next, folder, job.id, "a job recovered as interrupted+failed") { next.bind(id: job.id, taskID: UUID(), requestID: request) }
        print("PASS bind after restart")
    }

    do {
        let (registry, owner, _) = try store()
        let job = registry.add(text: "합성 저장 실패 검사")
        _ = registry.handoff(for: job.id)
        let other = registry.add(text: "다른 합성 작업")
        owner.beforeWrite = { if $0 == .manifest { throw CocoaError(.fileWriteOutOfSpace) } }
        let task = UUID(), request = UUID()
        try require(registry.bind(id: job.id, taskID: task, requestID: request, openingID: job.openingID), "a bind whose own save faults -> true")
        try require(registry.persistenceError != nil, "a bind whose own save faults sets persistenceError")
        let held = registry.job(other.id)
        try require(!registry.bind(id: other.id, taskID: UUID(), requestID: UUID()), "bind while persistenceError is set -> false")
        try require(!registry.prepareRequest(id: other.id, openingID: other.openingID, requestID: UUID()), "prepareRequest while persistenceError is set -> false")
        try require(registry.job(other.id)?.taskID == held?.taskID && registry.job(other.id)?.requestID == held?.requestID,
                    "while persistenceError is set, memory is unchanged")
        owner.beforeWrite = nil
        print("PASS bind storage fault")
    }
}
