import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

private actor OutboxLine {
    var online = false
    var dropReplyFor: String?
    func set(_ value: Bool) { online = value }
    func dropReply(_ words: String) { dropReplyFor = words }
    func dropsReply(_ bytes: Data) -> Bool {
        guard let words = dropReplyFor, String(decoding: bytes, as: UTF8.self).contains(words) else { return false }
        dropReplyFor = nil
        return true
    }
}

private actor OutboxHeard {
    private(set) var prompts: [String] = []
    func reply(_ prompt: String) -> String { prompts.append(prompt); return "네: " + prompt }
}

extension SelfTest {
    @MainActor static func phoneOutboxCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-outbox-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = ScratchDefaults.path("darvis.selftest.outbox.\(UUID().uuidString)")
        defer { ScratchDefaults.discard(suite) }
        let store = try TaskStore(directory: root)
        let heard = OutboxHeard()
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [],
                              conversation: .init { prompt, _, _, _ in await heard.reply(prompt) }, approvalDirectory: root)
        let line = OutboxLine()
        let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
        let client = RemoteClient(endpoint: endpoint, transport: { bytes, _ in
            guard await line.online else { throw DarvisError.transport("Mac과의 연결을 확인하지 못했어요.") }
            let reply = try await HostRPC.handle(bytes, client: host)
            if await line.dropsReply(bytes) { throw DarvisError.transport("Mac과의 연결을 확인하지 못했어요.") }
            return reply
        })
        let model = DarvisViewModel()
        model.outboxSuiteName = suite
        model.configure(client: client, label: "test")
        func settle() async throws {
            for _ in 0..<200 where model.isRefreshing || model.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await settle()
        try require(!model.isConnected, "the phone starts out of reach")
        for words in ["첫째 말", "둘째 말"] {
            model.draft = words
            model.send()
        }
        let saved = PhoneOutbox(endpoint: endpoint, suiteName: suite)
        try require(saved.items.map(\.text) == ["첫째 말", "둘째 말"], "both lines wait on the phone, in order, on disk")
        try require(model.draft.isEmpty && model.errorMessage == "Mac 끊김 · 연결되면 2건 보내기", "the composer clears and says what waits")
        await line.dropReply("첫째 말")
        await line.set(true)
        model.refresh()
        for _ in 0..<500 {
            if await heard.prompts.count >= 2, saved.items.isEmpty, !model.isBusy { break }
            try await Task.sleep(for: .milliseconds(10))
            model.refresh()
        }
        let prompts = await heard.prompts
        try require(await line.dropReplyFor == nil, "the first line's reply was really lost once")
        try require(prompts == ["첫째 말", "둘째 말"], "the Mac hears both lines once, in the order typed, though the first reply was lost: \(prompts)")
        try require(saved.items.isEmpty && model.draft.isEmpty, "the outbox empties and the composer is left clean")
        await line.set(false)
        model.refresh()
        try await settle()
        model.draft = "셋째 말"
        model.send()
        guard let waiting = saved.first else { throw CheckError.failed("the third line waits") }
        try require(model.holdOutboxLine(waiting.id), "a waiting line can be opened for editing")
        try require(PhoneOutbox(endpoint: endpoint, suiteName: suite).isHeld, "the hold is on disk (survives a restart)")
        await line.set(true)
        for _ in 0..<60 { model.refresh(); try await Task.sleep(for: .milliseconds(10)) }
        try await settle()
        try require(await heard.prompts.count == 2 && saved.items.count == 1, "nothing is sent while a line is being edited")
        try require(model.finishOutboxEdit(waiting.id, text: "셋째 말 고침"), "저장 ends the hold")
        for _ in 0..<500 {
            if await heard.prompts.count >= 3, saved.items.isEmpty, !model.isBusy { break }
            try await Task.sleep(for: .milliseconds(10))
            model.refresh()
        }
        try require(await heard.prompts.last == "셋째 말 고침" && saved.items.isEmpty, "the edited words go once the hold ends")
        await line.set(false)
        model.refresh()
        try await settle()
        for index in 0..<PhoneOutbox.maxItems { saved.append(PhoneOutboxItem(text: "줄 \(index)", followUpTaskID: nil)) }
        model.draft = "넘친 말"
        model.send()
        try require(model.draft == "넘친 말" && model.errorMessage == "보내기 실패 · Mac 끊김", "a full outbox leaves the words in the composer")
        try require(model.canQueueOffline, "a paired phone may press send with its Mac out of reach")
        try require(saved.saveEdit(saved.items[0].id, text: "") && saved.items.count == PhoneOutbox.maxItems - 1, "버리기 (empty words) drops the line")
        let first = saved.items[0].id
        try require(saved.setHeld(first, true), "a never-sent line can be held")
        saved.keepEditText(first, "고치던 말")
        try require(PhoneOutbox(endpoint: endpoint, suiteName: suite).items[0].editText == "고치던 말", "typed edit words are kept on disk")
        try require(!saved.saveEdit(first, text: String(repeating: "가", count: 1_001)) && saved.items[0].held == true,
                    "an edit over the limit is refused and the line stays held")
        try require(saved.setHeld(first, false) && saved.markAttempted(first) && !saved.setHeld(first, true),
                    "a line sent once can no longer be edited")
        let modeSuite = "darvis.selftest.outbox.mode.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: modeSuite) }
        let modeBox = PhoneOutbox(endpoint: endpoint, suiteName: modeSuite)
        let workItem = PhoneOutboxItem(text: "테스트 추가해 줘", followUpTaskID: nil, composerMode: .work)
        try require(modeBox.append(workItem) && modeBox.items.first?.composerMode == .work, "outbox keeps composerMode on disk")
        try require(modeBox.saveEdit(workItem.id, text: "테스트 두 개 추가해 줘") && modeBox.items.first?.composerMode == .work,
                    "editing an outbox line preserves composerMode")
        print("PHONE_OUTBOX_OK")
    }
}
