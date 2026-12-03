import AVFoundation
import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func phoneThoughtsCheck() async throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-phone-thoughts-\(UUID().uuidString)", isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: scratch)
        HostThoughts.bind(base: nil)
        DarvisProfile.setGuestForTesting(nil)
    }
    DarvisProfile.setGuestForTesting(false)
    let base = scratch.appendingPathComponent("Darvis", isDirectory: true)
    let store = ThoughtStore(base: base)
    try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
    let outside = scratch.appendingPathComponent("outside-secret.txt")
    try Data("not a memo".utf8).write(to: outside)

    let now = Date()
    var three = ThoughtRecord(startedAt: now.addingTimeInterval(-600))
    try stageFolder(store, three.id)
    three.segments = ["segment-000.caf", "segment-001.caf", "segment-002.caf"]
    for (index, seconds) in [30.0, 30.0, 12.5].enumerated() {
        try writeTone(store.folder(three.id).appendingPathComponent(three.segments[index]), seconds: seconds, pitch: 220 + 110 * Double(index))
    }
    three.segmentDurations = [30, 30, 12.5]
    three.duration = 72.5
    three.segmentTexts = ["처음 생각 정리", "두번째 조각 이야기", "마지막 한마디"]
    three.segmentWords = [
        [ThoughtWord(text: "처음", start: 0.2, end: 0.6), ThoughtWord(text: "생각", start: 0.8, end: 1.2), ThoughtWord(text: "정리", start: 1.4, end: 2)],
        [ThoughtWord(text: "두번째", start: 0.5, end: 1), ThoughtWord(text: "조각", start: 1.2, end: 1.6), ThoughtWord(text: "이야기", start: 2, end: 2.6)],
        [ThoughtWord(text: "마지막", start: 4, end: 4.5), ThoughtWord(text: "한마디", start: 4.8, end: 5.5)]
    ]
    three.transcript = ThoughtTranscript.join(three.segmentTexts)
    three.organized = ThoughtOrganized(echo: "정리", memos: [ThoughtMemo(title: "폰에서 메모 듣기", body: "본문", tag: "tech")])
    three.status = .done
    three.endedAt = three.startedAt.addingTimeInterval(72.5)
    try store.save(three)

    var live = ThoughtRecord(startedAt: now.addingTimeInterval(-30))
    try stageFolder(store, live.id)
    live.segments = ["segment-000.caf"]
    try writeTone(store.folder(live.id).appendingPathComponent("segment-000.caf"), seconds: 2, pitch: 330)
    live.segmentTexts = [nil]
    try store.save(live)

    var linked = ThoughtRecord(startedAt: now.addingTimeInterval(-3_600))
    try stageFolder(store, linked.id)
    linked.segments = ["segment-000.caf"]
    linked.segmentTexts = ["링크"]
    linked.status = .done
    try FileManager.default.createSymbolicLink(at: store.folder(linked.id).appendingPathComponent("segment-000.caf"), withDestinationURL: outside)
    try store.save(linked)

    HostThoughts.bind(base: base)
    try require(HostThoughts.bound?.root.standardizedFileURL == store.root.standardizedFileURL, "ThoughtCenter's base binds its thoughts store")

    let directory = scratch.appendingPathComponent("tasks", isDirectory: true)
    let host = HostClient(store: try TaskStore(directory: directory), codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
    let listener = PairedListener()
    let endpoint = try await startOnFreePort(listener, name: "Phone thoughts check") { try await HostRPC.handle($0, client: host) }
    let remote = RemoteClient(endpoint: endpoint)

    try require(try await remote.info().supportsThoughts == true, "info says the Mac serves thoughts while its store is bound")
    try require(try await remote.thoughtSupport(), "the phone sees the support flag")
    let listed = try await remote.thoughtList()
    try require(listed.map(\.id) == [live.id, three.id, linked.id], "the list is newest first with every memo")
    let listedThree = try unwrapThought(listed.first { $0.id == three.id }, "the 3-piece memo is listed")
    let recordBytes = try Data(contentsOf: store.folder(three.id).appendingPathComponent(ThoughtStore.recordName))
    try require(listedThree.status == .done && abs(listedThree.duration - 72.5) < 0.001 && listedThree.playable
                && listedThree.title == "폰에서 메모 듣기" && listedThree.hash == ThoughtFiles.hash(try ThoughtStore.encode(PhoneTaskFilter.thought(three)))
                && !listedThree.hash.isEmpty,
                "the 3-piece memo: done, 72.5 s, playable, organized title, hash of its phone copy (\(recordBytes.count) bytes on the Mac)")
    try require(listed.first { $0.id == live.id }.map { $0.status == .recording && !$0.playable } == true, "a recording memo is listed, not playable")
    let rawList = try await PairedTransport.request(JSONEncoder().encode(HostCall.thoughtList(offset: 0)), endpoint: endpoint)
    try require(rawList.count < 4_000_000, "the list reply is under the 4,000,000-byte reply frame (\(rawList.count) bytes)")
    guard case .thoughts(let rest, let restNext) = try JSONDecoder().decode(HostReply.self, from: try await PairedTransport.request(
        JSONEncoder().encode(HostCall.thoughtList(offset: 1)), endpoint: endpoint)) else { throw CheckError.failed("offset 1: no page") }
    try require(rest.map(\.id) == [three.id, linked.id] && restNext == nil, "a page from offset 1 continues the list")
    try require(try await rawFailure(.thoughtList(offset: 99), endpoint) != nil, "an offset past the end is refused")

    let phoneBase = scratch.appendingPathComponent("phone", isDirectory: true)
    try await phoneThoughtRefreshOrderCheck(base: scratch.appendingPathComponent("refresh-order"), memo: listedThree, source: remote)
    let cache = PhoneThoughtCache(base: phoneBase, computer: endpoint.identity)
    let fetched = try await cache.refreshList(from: remote)
    try require(fetched == listed && cache.savedList() == listed && cache.remembersSupport, "the phone keeps the list and remembers the Mac supports memos")
    let copy = try await cache.download(listedThree, from: remote)
    try require(copy.path.hasPrefix(cache.root.path), "the copy sits in this computer's cache folder")
    for name in three.segments {
        let mac = try Data(contentsOf: store.folder(three.id).appendingPathComponent(name))
        let phone = try Data(contentsOf: copy.appendingPathComponent(name))
        try require(mac == phone, "\(name) is byte-identical on the phone (\(phone.count) bytes)")
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let phoneRecord = try decoder.decode(ThoughtRecord.self, from: Data(contentsOf: copy.appendingPathComponent(ThoughtStore.recordName)))
    try require(phoneRecord == store.load(three.id), "a harmless memo's thought.json arrives on the phone unchanged in content")
    let macTimeline = ThoughtTimeline(record: three, durations: ThoughtFiles.lengths(three, folder: store.folder(three.id), measure: ThoughtAudio.duration))
    let phoneTimeline = ThoughtTimeline(record: phoneRecord, durations: ThoughtFiles.lengths(phoneRecord, folder: copy, measure: ThoughtPieceAudio.duration))
    try require(!macTimeline.words.isEmpty && phoneTimeline == macTimeline, "the phone's timeline equals the Mac's (\(phoneTimeline.words.count) words)")
    for time in [0.0, 31, 65] {
        try require(phoneTimeline.index(at: time) == macTimeline.index(at: time), "index(at: \(time)) is the same on both (\(phoneTimeline.index(at: time).map(String.init) ?? "nil"))")
    }
    try require(phoneTimeline.index(at: 31) != nil && phoneTimeline.index(at: 65) != nil, "31 s and 65 s fall on words")
    for index in [0, 4, 7] {
        try require(phoneTimeline.start(of: index) == macTimeline.start(of: index), "start(of: \(index)) is the same on both (\(phoneTimeline.start(of: index)) s)")
    }
    var unmeasured = phoneRecord
    unmeasured.segmentDurations = nil
    let measured = ThoughtFiles.lengths(unmeasured, folder: copy, measure: ThoughtPieceAudio.duration)
    try require(zip(measured, [30.0, 30, 12.5]).allSatisfy { abs($0 - $1) < 0.01 }, "pieces without stored lengths are measured on the phone (\(measured))")
    try require(ThoughtFiles.lengths(unmeasured, folder: scratch, measure: ThoughtPieceAudio.duration) == [0, 0, 0], "an unreadable piece counts 0")

    var parts = 0
    var offset = 0
    repeat {
        let bytes = try await PairedTransport.request(JSONEncoder().encode(HostCall.thoughtRead(id: three.id, name: "segment-000.caf", offset: offset)), endpoint: endpoint)
        try require(bytes.count < 4_000_000, "a part reply is under the reply frame (\(bytes.count) bytes)")
        guard case .thoughtPart(let part) = try JSONDecoder().decode(HostReply.self, from: bytes) else { throw CheckError.failed("no part") }
        try require(part.offset == offset && part.version == listedThree.hash && !part.data.isEmpty, "part \(parts) starts at \(offset), tagged with the memo's hash")
        offset += part.data.count
        parts += 1
        if offset >= part.total { break }
    } while parts < 10

    try await secretMemoCheck(store: store, remote: remote, endpoint: endpoint, cache: cache, startedAt: now.addingTimeInterval(-7_200))

    try require(try await rawFailure(.thoughtRead(id: UUID(), name: ThoughtStore.recordName, offset: 0), endpoint) != nil, "an unknown id is refused")
    for name in ["../x", "/etc/hosts", "segment-999.caf", "../\(linked.id.uuidString)/thought.json", ".", ""] {
        try require(try await rawFailure(.thoughtRead(id: three.id, name: name, offset: 0), endpoint) != nil, "piece name “\(name)” is refused")
    }
    try require(!ThoughtFiles.isSafePieceName("../x", record: three) && !ThoughtFiles.isSafePieceName("/etc/hosts", record: three)
                && !ThoughtFiles.isSafePieceName("segment-999.caf", record: three) && ThoughtFiles.isSafePieceName("segment-001.caf", record: three),
                "the safe-name rule takes only names the record lists")
    try require(try await rawFailure(.thoughtRead(id: linked.id, name: "segment-000.caf", offset: 0), endpoint) != nil,
                "a listed piece that is a symlink out of the store is refused")
    var escaped = three
    escaped.segments = ["../../outside-secret.txt"]
    try require(!ThoughtFiles.isSafePieceName("../../outside-secret.txt", record: escaped), "a record listing an escaping name is still refused")
    let liveRecord = try await rawFailure(.thoughtRead(id: live.id, name: ThoughtStore.recordName, offset: 0), endpoint)
    let livePiece = try await rawFailure(.thoughtRead(id: live.id, name: "segment-000.caf", offset: 0), endpoint)
    try require(liveRecord != nil && livePiece != nil, "a memo still recording is listed but not readable")
    try require(try await rawFailure(.thoughtRead(id: three.id, name: "segment-000.caf", offset: -1), endpoint) != nil, "a negative offset is refused")

    three.organized?.memos[0].title = "다시 정리한 제목"
    try store.save(three)
    let changed = try await cache.refreshList(from: remote)
    let changedThree = try unwrapThought(changed.first { $0.id == three.id }, "the changed memo is listed")
    try require(changedThree.hash != listedThree.hash && cache.cached(three.id)?.hash == listedThree.hash, "the list reports a new hash; the cache still has the old copy")
    let refreshed = try await cache.download(changedThree, from: remote)
    try require(cache.cached(three.id)?.hash == changedThree.hash && cache.cached(three.id)?.record.organized?.memos.first?.title == "다시 정리한 제목"
                && refreshed == copy, "opening the changed memo replaces the copy")
    let failing = ThoughtSummary(id: three.id, title: nil, startedAt: three.startedAt, duration: 72.5, status: .done, playable: true, hash: "different")
    do {
        _ = try await cache.download(failing, from: FailingThoughtSource(inner: remote, failPieces: true))
        throw CheckError.failed("a failed refresh succeeded")
    } catch is CheckError { throw CheckError.failed("a failed refresh succeeded") } catch {}
    try require(cache.cached(three.id)?.hash == changedThree.hash, "a failed refresh keeps the old copy")
    try require(!FileManager.default.subpaths(atPath: cache.root.path)!.contains { $0.contains(".incoming") }, "a failed refresh leaves no half folder")

    three.organized?.memos[0].title = "세 번째 제목"
    try store.save(three)
    let link = SwitchingThoughtSource(inner: remote)
    let model = PhoneThoughts()
    model.attach(computer: endpoint.identity, source: link, base: phoneBase)
    await model.refresh()
    let flaky = try unwrapThought(model.memo(three.id), "the re-organized memo has a memo screen")
    link.failPieces = true
    await flaky.load()
    try require(flaky.notice == PhoneThoughtMemo.staleNotice && flaky.record?.organized?.memos.first?.title == "다시 정리한 제목",
                "a failed download shows the saved copy with the notice")
    link.failPieces = false
    let reopened = try unwrapThought(model.memo(three.id), "reopening finds the memo")
    await reopened.load()
    try require(reopened.notice == nil && reopened.record?.organized?.memos.first?.title == "세 번째 제목"
                && cache.cached(three.id)?.record.organized?.memos.first?.title == "세 번째 제목",
                "reopening after the connection is back fetches the newer version")
    let changedNow = try await cache.refreshList(from: remote)

    await listener.stop()
    do { _ = try await cache.refreshList(from: remote); throw CheckError.failed("the list came from a stopped Mac") }
    catch is CheckError { throw CheckError.failed("the list came from a stopped Mac") } catch {}
    try require(cache.savedList().map(\.id) == changedNow.map(\.id) && cache.cached(three.id) != nil, "offline: the saved list and the cached memo stay")
    try await listener.start(endpoint: endpoint, bindHost: endpoint.host) { try await HostRPC.handle($0, client: host) }

    try FileManager.default.removeItem(at: store.folder(three.id))
    let afterTrash = try await cache.refreshList(from: remote)
    try require(!afterTrash.contains { $0.id == three.id } && cache.cached(three.id) == nil
                && !FileManager.default.fileExists(atPath: copy.path), "a memo the Mac no longer lists leaves the cache")

    DarvisProfile.setGuestForTesting(true)
    HostThoughts.bind(base: base)
    try require(HostThoughts.bound == nil, "a guest build does not bind a store outside Darvis Guest")
    try require(try await remote.info().supportsThoughts == nil, "guest without its own store: no thoughts flag")
    try require(try await rawFailure(.thoughtList(offset: 0), endpoint) != nil, "guest without its own store: the list is refused")
    let guestBase = scratch.appendingPathComponent("Darvis Guest", isDirectory: true)
    let guestStore = ThoughtStore(base: guestBase)
    try FileManager.default.createDirectory(at: guestStore.root, withIntermediateDirectories: true)
    var guestMemo = try guestStore.create()
    guestMemo.status = .done
    try guestStore.save(guestMemo)
    HostThoughts.bind(base: guestBase)
    let guestList = try await remote.thoughtList()
    try require(guestList.map(\.id) == [guestMemo.id], "a guest Mac lists only its Darvis Guest store")
    try require(try await rawFailure(.thoughtRead(id: linked.id, name: ThoughtStore.recordName, offset: 0), endpoint) != nil, "a guest Mac cannot read Alex's memo by id")
    let guestCache = PhoneThoughtCache(computer: endpoint.identity)
    try require(guestCache.root.path.contains("/Darvis Guest/thoughts-cache/"), "the guest phone cache sits under Darvis Guest (\(guestCache.root.path))")
    DarvisProfile.setGuestForTesting(false)
    try require(!PhoneThoughtCache(computer: endpoint.identity).root.path.contains("Darvis Guest"), "Alex's build caches under Darvis")

    HostThoughts.bind(base: nil)
    try require(try await remote.info().supportsThoughts == nil, "unbound: no thoughts flag")
    try await expectThoughtFailure(RemoteClient.thoughtsUnsupported) { _ = try await remote.thoughtList() }
    await listener.stop()
    print("DARVIS_PHONE_THOUGHTS_OK")
}

@MainActor private func secretMemoCheck(store: ThoughtStore, remote: RemoteClient, endpoint: PairingEndpoint, cache: PhoneThoughtCache,
                                        startedAt: Date) async throws {
    let key = String(repeating: "Zq9x", count: 6)
    let spoken = "배포 설정은 token=" + key + " 으로 했어"
    var keyed = ThoughtRecord(startedAt: startedAt)
    try stageFolder(store, keyed.id)
    keyed.segments = ["segment-000.caf"]
    try writeTone(store.folder(keyed.id).appendingPathComponent("segment-000.caf"), seconds: 3, pitch: 440)
    keyed.segmentDurations = [3]
    keyed.duration = 3
    keyed.segmentTexts = [spoken]
    keyed.segmentWords = [[ThoughtWord(text: "배포", start: 0.1, end: 0.4), ThoughtWord(text: "설정은", start: 0.5, end: 0.9),
                           ThoughtWord(text: "token=" + key, start: 1, end: 2), ThoughtWord(text: "으로", start: 2.1, end: 2.4),
                           ThoughtWord(text: "했어", start: 2.5, end: 2.9)]]
    keyed.transcript = spoken
    keyed.organized = ThoughtOrganized(echo: "배포 키는 token=" + key, memos: [ThoughtMemo(title: "배포 token=" + key, body: "본문", tag: "tech")])
    keyed.status = .done
    keyed.endedAt = startedAt.addingTimeInterval(3)
    try store.save(keyed)
    let rawBytes = try Data(contentsOf: store.folder(keyed.id).appendingPathComponent(ThoughtStore.recordName))
    let rawHash = ThoughtFiles.hash(rawBytes)

    let old = OldMacThoughtSource(inner: remote, store: store)
    let stale = ThoughtSummary(id: keyed.id, title: nil, startedAt: startedAt, duration: 3, status: .done, playable: true, hash: rawHash)
    _ = try await cache.download(stale, from: old)
    try require(cache.cached(keyed.id)?.hash == rawHash && cache.cached(keyed.id)?.record.transcript == spoken,
                "staged: the phone holds the unfiltered copy from a Mac before the gate")

    let listed = try unwrapThought(try await remote.thoughtList().first { $0.id == keyed.id }, "the keyed memo is listed")
    try require(listed.title == SecretText.Strict.hiddenLine, "the list title of a memo titled with a key is the hidden line")
    try require(listed.hash != rawHash, "the gated copy has its own hash, not the Mac file's")

    var served = Data()
    var offset = 0
    var parts = 0
    repeat {
        let bytes = try await PairedTransport.request(JSONEncoder().encode(HostCall.thoughtRead(id: keyed.id, name: ThoughtStore.recordName, offset: offset)),
                                                      endpoint: endpoint)
        guard case .thoughtPart(let part) = try JSONDecoder().decode(HostReply.self, from: bytes) else { throw CheckError.failed("no record part") }
        try require(part.version == listed.hash, "record part \(parts) carries the gated copy's version")
        served.append(part.data)
        offset += part.data.count
        parts += 1
        if offset >= part.total { break }
    } while parts < 20
    try require(String(decoding: served, as: UTF8.self).range(of: key) == nil && ThoughtFiles.hash(served) == listed.hash,
                "the key is in none of the thought.json bytes sent to the phone (\(served.count) bytes)")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let sent = try decoder.decode(ThoughtRecord.self, from: served)
    try require(sent.transcript == SecretText.Strict.hiddenLine && sent.segmentTexts == [SecretText.Strict.hiddenLine],
                "transcript and piece text reach the phone only as the hidden line")
    try require(sent.segmentWords == [[]], "every timed word array is sent empty")
    try require(sent.organized?.echo == SecretText.Strict.hiddenLine && sent.organized?.memos.first?.title == SecretText.Strict.hiddenLine
                && sent.organized?.memos.first?.body == "본문", "organized texts with the key are hidden; a harmless body stays")
    try require(sent.segments == keyed.segments && sent.segmentDurations == keyed.segmentDurations && sent.duration == keyed.duration,
                "piece names and lengths stay, so the audio still lines up")
    try require(try Data(contentsOf: store.folder(keyed.id).appendingPathComponent(ThoughtStore.recordName)) == rawBytes,
                "the Mac's own thought.json is unchanged")

    let copy = try await cache.download(listed, from: remote)
    let cached = try unwrapThought(cache.cached(keyed.id), "the gated copy is cached")
    let phoneJSON = try Data(contentsOf: copy.appendingPathComponent(ThoughtStore.recordName))
    try require(cached.hash == listed.hash && cached.record == sent && String(decoding: phoneJSON, as: UTF8.self).range(of: key) == nil,
                "the cached unfiltered copy is replaced by the gated one (hash \(cached.hash.prefix(8)) != \(rawHash.prefix(8)))")
    let macPiece = try Data(contentsOf: store.folder(keyed.id).appendingPathComponent("segment-000.caf"))
    let phonePiece = try Data(contentsOf: copy.appendingPathComponent("segment-000.caf"))
    let length = ThoughtPieceAudio.duration(copy.appendingPathComponent("segment-000.caf")) ?? 0
    try require(macPiece == phonePiece && abs(length - 3) < 0.01, "the audio piece arrives byte-identical and still decodes (\(length) s)")

    try spokenGateRows()
    try FileManager.default.removeItem(at: store.folder(keyed.id))
}

private func spokenGateRows() throws {
    let hidden = SecretText.Strict.hiddenLine
    var split = ThoughtRecord()
    split.segments = ["a.caf", "b.caf"]
    split.segmentTexts = ["그 api", "key 는 파랑"]
    split.segmentWords = [[ThoughtWord(text: "그", start: 0, end: 0.2), ThoughtWord(text: "api", start: 0.3, end: 0.6)],
                          [ThoughtWord(text: "key", start: 0, end: 0.3), ThoughtWord(text: "는", start: 0.4, end: 0.5)]]
    try require((split.segmentWords ?? []).allSatisfy { ($0 ?? []).allSatisfy { !SecretText.Strict.trips($0.text) } }, "staged: no single word trips the gate")
    let splitSent = PhoneTaskFilter.thought(split)
    try require(splitSent.segmentWords == [[], []] && splitSent.segmentTexts == [hidden, hidden],
                "words that trip only together: every word list empty, every piece text hidden")

    let value = String(repeating: "Wv7k", count: 6)
    var cut = ThoughtRecord()
    cut.segments = ["a.caf", "b.caf"]
    cut.segmentTexts = ["배포할 때 쓰는 api", "key 는 " + value + " 이야"]
    cut.transcript = ThoughtTranscript.join(cut.segmentTexts)
    let cutSent = PhoneTaskFilter.thought(cut)
    let cutTexts = cutSent.segmentTexts.compactMap { $0 } + [cutSent.transcript ?? ""]
    try require(!cutTexts.contains { $0.contains(value) } && cutSent.segmentTexts == [hidden, hidden],
                "a key cut across two pieces reaches no piece text (both are the hidden line)")

    var metrics = ThoughtRecord()
    metrics.segments = ["a.caf"]
    metrics.segmentTexts = ["Key metrics for the API."]
    metrics.transcript = "Key metrics for the API."
    metrics.segmentWords = [["Key", "metrics", "for", "the", "API."].enumerated().map {
        ThoughtWord(text: $0.element, start: Double($0.offset) * 0.4, end: Double($0.offset) * 0.4 + 0.3)
    }]
    try require(PhoneTaskFilter.thought(metrics) == metrics, "\"Key metrics for the API.\" keeps its texts and timings")

    let token = "ghp_" + String(repeating: "Ab3d", count: 9)
    var lone = ThoughtRecord()
    lone.segments = ["a.caf"]
    lone.segmentTexts = ["오늘 배포 끝났어"]
    lone.transcript = "오늘 배포 끝났어"
    lone.segmentWords = [[ThoughtWord(text: "오늘", start: 0, end: 0.3), ThoughtWord(text: token, start: 0.4, end: 1),
                          ThoughtWord(text: "끝났어", start: 1.1, end: 1.5)]]
    try require(SecretText.Strict.trips(token), "staged: the lone word trips on its own")
    let loneSent = PhoneTaskFilter.thought(lone)
    try require(loneSent.segmentWords == [[]] && loneSent.segmentTexts == [hidden] && loneSent.transcript == hidden,
                "a single key-like timed word empties the words and hides the texts")
}

private struct OldMacThoughtSource: ThoughtSource {
    let inner: RemoteClient
    let store: ThoughtStore
    func thoughtSupport() async throws -> Bool { true }
    func thoughtList() async throws -> [ThoughtSummary] { try await inner.thoughtList() }
    func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart {
        let raw = try Data(contentsOf: store.folder(id).appendingPathComponent(ThoughtStore.recordName))
        if name == ThoughtStore.recordName {
            return ThoughtPart(data: raw.subdata(in: offset..<raw.count), offset: offset, total: raw.count, version: ThoughtFiles.hash(raw))
        }
        var part = try await inner.thoughtRead(id: id, name: name, offset: offset)
        part.version = ThoughtFiles.hash(raw)
        return part
    }
}

private struct FailingThoughtSource: ThoughtSource {
    let inner: RemoteClient
    let failPieces: Bool
    func thoughtSupport() async throws -> Bool { try await inner.thoughtSupport() }
    func thoughtList() async throws -> [ThoughtSummary] { try await inner.thoughtList() }
    func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart {
        if failPieces, name != ThoughtStore.recordName { throw DarvisError.transport("끊김") }
        return try await inner.thoughtRead(id: id, name: name, offset: offset)
    }
}

private final class SwitchingThoughtSource: ThoughtSource, @unchecked Sendable {
    let inner: RemoteClient
    private let lock = NSLock()
    private var failing = false
    var failPieces: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
    init(inner: RemoteClient) { self.inner = inner }
    func thoughtSupport() async throws -> Bool { try await inner.thoughtSupport() }
    func thoughtList() async throws -> [ThoughtSummary] { try await inner.thoughtList() }
    func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart {
        if failPieces, name != ThoughtStore.recordName { throw DarvisError.transport("끊김") }
        return try await inner.thoughtRead(id: id, name: name, offset: offset)
    }
}

private func stageFolder(_ store: ThoughtStore, _ id: UUID) throws {
    try FileManager.default.createDirectory(at: store.folder(id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}

private func writeTone(_ url: URL, seconds: Double, pitch: Double) throws {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let frames = AVAudioFrameCount(seconds * 16_000)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames), let channel = buffer.floatChannelData?[0] else {
        throw CheckError.failed("no buffer")
    }
    buffer.frameLength = frames
    for index in 0..<Int(frames) { channel[index] = Float(0.2 * sin(2 * .pi * pitch * Double(index) / 16_000)) }
    try file.write(from: buffer)
}

private func rawFailure(_ call: HostCall, _ endpoint: PairingEndpoint) async throws -> String? {
    let bytes = try await PairedTransport.request(JSONEncoder().encode(call), endpoint: endpoint)
    guard case .failure(let message) = try JSONDecoder().decode(HostReply.self, from: bytes) else { return nil }
    return message
}

private func expectThoughtFailure(_ message: String, _ body: () async throws -> Void) async throws {
    do { try await body() } catch {
        guard error.localizedDescription == message else { throw CheckError.failed("expected “\(message)”, got “\(error.localizedDescription)”") }
        print("PASS: refused: \(message)")
        return
    }
    throw CheckError.failed("expected refusal “\(message)”")
}

private func unwrapThought<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    print("PASS: \(label)")
    return value
}
