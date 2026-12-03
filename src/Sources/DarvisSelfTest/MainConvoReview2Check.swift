import Foundation
import DarvisCore
import DarvisHost

func mainConvoReview2Rows() async throws {
    let suite = "app.darvis.selftest.main-convo-review-2.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("defaults suite") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let choices = ConversationModelChoice(defaults: defaults)

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-main-convo-review-2-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try TaskStore(directory: directory)
    let conversation = LocalConversation(responder: { _, _, chain, _ in
        choices.resolution(chain: chain, firstTurn: ConversationTurn.id == chain, settings: .gpt, requested: ConversationTurn.startEngine).engine.rawValue
    }, begin: { chain in
        _ = choices.resolution(chain: chain, firstTurn: ConversationTurn.id == chain, settings: .gpt, requested: ConversationTurn.startEngine)
    })
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: directory)
    func answered(_ request: TaskRequest) async throws -> TaskRecord {
        let record = try await host.submit(request)
        return try await SelfTest.inputRecord(store, id: record.id) { $0.status.isTerminal }
    }
    choices.choosePending(.chatGPTKey)
    let phone = try await answered(TaskRequest(kind: .conversation, prompt: "오늘 저녁 메뉴 추천해 줘", target: "Darvis"))
    try require(phone.result == "gpt" && choices.stored(phone.id) == .gpt && choices.pendingForRequest == .chatGPTKey,
                "review-2 F1: a new phone conversation starts on the Settings choice (GPT) and leaves the Mac draft's ChatGPT pick alone")
    var macRequest = TaskRequest(kind: .conversation, prompt: "내 질문에도 답해 줘", target: "Darvis")
    macRequest.conversationEngine = choices.pendingForRequest?.rawValue
    let mac = try await answered(macRequest)
    choices.adoptPending(sent: macRequest.conversationEngine.flatMap(ConversationEngine.init(rawValue:)), root: mac.id)
    try require(mac.result == "chatgpt-key" && choices.stored(mac.id) == .chatGPTKey && choices.pendingForRequest == nil,
                "review-2 F1: the Mac draft's own first request starts on ChatGPT; the composer then has no pick left")
    var bogus = TaskRequest(kind: .conversation, prompt: "안녕", target: "Darvis")
    bogus.conversationEngine = "claude-api-key"
    var wrongKind = TaskRequest(kind: .launchApp, prompt: "메모 열어 줘", target: "메모")
    wrongKind.conversationEngine = ConversationEngine.chatGPTKey.rawValue
    var refused = 0
    for request in [bogus, wrongKind] {
        do { _ = try await host.submit(request) } catch DarvisError.invalidRequest { refused += 1 }
    }
    try require(refused == 2, "review-2 F1: an unknown engine name, or an engine on a non-conversation request, is refused")

    choices.choosePending(.chatGPTKey)
    let sent = choices.pendingForRequest
    let queuedRoot = UUID()
    choices.adoptPending(sent: sent, root: queuedRoot)
    choices.choose(.claude, for: queuedRoot)
    let bound = choices.resolution(chain: queuedRoot, firstTurn: true, settings: .gpt, requested: sent).engine
    let unrelated = choices.resolution(chain: UUID(), firstTurn: true, settings: .gpt, requested: nil).engine
    try require(bound == .claude && unrelated == .gpt && choices.pendingForRequest == nil,
                "review-2 F1: a pick on the root before its turn begins wins; an unrelated new conversation follows Settings")

    choices.choosePending(.chatGPTKey)
    let inFlight = choices.pendingForRequest
    choices.choosePending(.grokKey)
    let flightRoot = UUID()
    let firstTurn = choices.resolution(chain: flightRoot, firstTurn: true, settings: .gpt, requested: inFlight).engine
    choices.adoptPending(sent: inFlight, root: flightRoot)
    try require(firstTurn == .chatGPTKey && choices.stored(flightRoot) == .grokKey && choices.pendingForRequest == nil
                && choices.resolution(chain: flightRoot, firstTurn: false, settings: .gpt, requested: nil).engine == .grokKey,
                "review-2 F1: a pick changed while the first request was on its way applies to that conversation's next turns")

    let shortcutRoot = UUID()
    let shortcut = LocalConversation(responder: { _, _, _, _ in throw CheckError.failed("the shortcut answers, no model") },
                                     fastIntents: FastIntentRunner(execute: { _, _ in .done("다음 곡으로 넘겼어요.") }),
                                     begin: { chain in
                                         _ = choices.resolution(chain: chain, firstTurn: ConversationTurn.id == chain, settings: .gpt,
                                                                requested: ConversationTurn.startEngine)
                                     })
    let shortcutAnswer = try await ConversationTurn.$id.withValue(shortcutRoot) {
        try await ConversationTurn.$startEngine.withValue(.grokKey) {
            try await shortcut.reply(to: "다음 곡", context: [], chain: shortcutRoot)
        }
    }
    try require(shortcutAnswer == "다음 곡으로 넘겼어요." && choices.stored(shortcutRoot) == .grokKey && choices.pendingForRequest == nil,
                "review-2 F1: a fast-intent first turn binds the engine its own request carried")
}
