import AppKit
import DarvisCore
import DarvisUI

@MainActor
func checkCanvasElementSend() async throws {
    struct Failure: Error, CustomStringConvertible {
        let note: String
        var description: String { "element send check: " + note }
    }
    func expect(_ value: Bool, _ note: String) throws {
        guard value else { throw Failure(note: note) }
        print("PASS: \(note)")
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-element-send-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    func fixture(steerable: Bool, slotsBusy: Bool = false) throws -> (model: DarvisViewModel, app: UUID, job: String) {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = DarvisViewModel(speech: ScriptedSpeechInput())
        model.voiceRepliesEnabled = false
        try model.callJobs.attach(try SwarmStore(directory: folder))
        let app = UUID()
        let job = model.callJobs.add(text: "커피 페이지 만들어 줘", steerable: steerable, destination: slotsBusy ? .coding : .research) // copy:fixture
        model.callJobs.bind(id: job.id, taskID: app, requestID: UUID())
        model.tasks = [TaskRecord(id: app, kind: .codex, title: "커피", prompt: "커피", target: "Codex", status: .running)] // copy:fixture
        if slotsBusy {
            guard model.callJobs.finishCoding(job.id, summary: "커피 페이지 완성") else { throw Failure(note: "fixture: job \(job.id) did not finish") } // copy:fixture
            for text in ["결제 모듈 버그 고쳐 줘", "로그인 코드 리팩터링 해 줘"] { model.callJobs.add(text: text, destination: .coding) } // copy:fixture
            guard model.callJobs.runningCount(.coding) == CallJobPool.codingCap else { 
                throw Failure(note: "fixture: coding slots not full: \(model.callJobs.snapshots(activeOnly: false).map { "\($0.id) \($0.state)" })")
            }
        } else {
            guard model.callJobs.job(job.id)?.state == .running else { throw Failure(note: "fixture: job \(job.id) is not running") }
        }
        return (model, app, job.id)
    }
    let refusing = try fixture(steerable: false), full = try fixture(steerable: false, slotsBusy: true), taking = try fixture(steerable: true)

    let controller = CallWindowController.shared
    let savedModel = controller.model
    let state = controller.state
    let savedLayout = state.layout, savedLive = state.liveApp
    defer {
        controller.visibleCancel()
        controller.state.canvasElement = nil
        controller.redlinePictures = []
        state.layout = savedLayout
        state.liveApp = savedLive
        controller.model = savedModel
    }

    func picked(_ app: UUID) throws -> CanvasElementEdit {
        guard var edit = CanvasElementEdit(app: app, selector: "body > main:nth-of-type(1) > button:nth-of-type(1)", tag: "button",
                                           text: "사기 TOKEN3", original: ["color": "rgb(0, 0, 0)"], rect: .zero) else { // copy:fixture
            throw Failure(note: "fixture: a tag-only path made no card")
        }
        edit.page = "http://127.0.0.1:5173/callback?code=TOKEN1#access_token=TOKEN2&token_type=Bearer"
        _ = edit.set("color", "#ff8a3d")
        edit.note = "더 눈에 띄게" // copy:fixture
        return edit
    }
    func press(_ what: String) throws {
        guard let token = controller.visible.token else { throw Failure(note: "no send card for \(what)") }
        if controller.visible.phase == .held { controller.visibleConfirm(token: token) } else { controller.visibleSendNow(token: token) }
    }
    func kept(_ edit: CanvasElementEdit) -> Bool {
        state.canvasElement == edit && state.canvasElement?.edits == ["color": "#ff8a3d"] && state.canvasElement?.note == "더 눈에 띄게" // copy:fixture
    }

    var model = refusing.model
    controller.model = model
    let refused = try picked(refusing.app)
    state.canvasElement = refused
    controller.sendElementEdit()
    try expect(kept(refused) && controller.visible.token != nil, "while the 2 s card shows, the element card stays")
    try press("the refusing job")
    try expect(model.callJobs.job(refusing.job)?.steerText == nil, "refused: job \(refusing.job) took no follow-up")
    try expect(kept(refused), "refused steer: the card stays with the same edits and note")

    controller.sendElementEdit()
    controller.visibleCancel()
    try expect(controller.visible.token == nil && kept(refused), "undone: the card stays")

    controller.sendElementEdit()
    _ = controller.consumeVisible("취소", typed: true)
    try expect(controller.visible.token == nil && kept(refused), "취소: the send is cancelled and the card stays")

    state.layout = .canvas
    state.liveApp = refused.app
    controller.sendElementEdit()
    try expect(controller.visible.token != nil, "Escape case: the 2 s card shows")
    controller.escape()
    try expect(controller.visible.token == nil && kept(refused), "Escape during the countdown: the send is cancelled and the card stays")
    controller.escape()
    try expect(kept(refused) && state.liveApp == refused.app, "Escape again: a card with changes and its live frame stay (only ✕ clears it)")
    let empty = CanvasElementEdit(app: refused.app, selector: "body > p:nth-of-type(1)", tag: "p", text: "a", original: [:], rect: .zero)
    state.canvasElement = empty
    controller.escape()
    try expect(state.canvasElement == empty && state.liveApp == refused.app, "Escape on a card with nothing in it: the card stays")
    state.canvasElement = refused
    controller.liveApp(.pick(true))
    try expect(!state.liveAppPicking && kept(refused), "고르기 over a card with changes: refused, the card stays")
    state.layout = savedLayout
    state.liveApp = savedLive

    model = full.model
    controller.model = model
    let busy = try picked(full.app)
    state.canvasElement = busy
    controller.sendElementEdit()
    try press("the finished coding job")
    try await Task.sleep(for: .milliseconds(300))
    try expect(model.callJobs.runningCount(.coding) == CallJobPool.codingCap && model.callJobs.job(full.job)?.state == .done,
               "slots busy: job \(full.job) was not reopened")
    try expect(kept(busy), "slots busy: the card stays with the same edits and note")

    model = taking.model
    controller.model = model
    let taken = try picked(taking.app)
    state.canvasElement = taken
    let waiting = [RedlineMark(number: 1, wordIndex: 0, path: root.appendingPathComponent("page-shot.png").path)]
    controller.redlinePictures = waiting
    controller.sendElementEdit()
    try press("the taking job")
    let steer = model.callJobs.job(taking.job)?.steerText ?? ""
    try expect(steer.contains("http://127.0.0.1:5173 ") && !steer.contains("callback") && steer.contains("color → #ff8a3d") && steer.contains("더 눈에 띄게") // copy:fixture
               && steer.contains("body > main:nth-of-type(1) > button:nth-of-type(1)"),
               "taken: job \(taking.job) got the change, the note, the tag path and the address")
    try expect(!["TOKEN1", "TOKEN2", "TOKEN3", "Bearer", "rgb(0, 0, 0)", "사기"].contains { steer.contains($0) }, "taken: no page token, page text or page value in \(steer)") // copy:fixture
    try expect(!steer.contains(".png") && !steer.contains("page-shot") && !steer.contains(root.path), "taken: the prompt references no image file")
    try expect(controller.redlinePictures == waiting, "taken: the waiting pictures still wait for a line of their own")
    try expect(kept(taken), "taken: the card stays with the same edits and note, to send again")

    controller.redlinePictures = []
    controller.sendElementEdit()
    try expect(controller.visible.token != nil && kept(taken), "the same card sends again")
    controller.visibleCancel()

    var keyed = try picked(taking.app)
    keyed.note = "토큰 ghp_" + String(repeating: "A1b2C3d4", count: 5) // copy:fixture
    state.canvasElement = keyed
    model.showCallNotice("-")
    let before = model.callJobs.job(taking.job)?.steerText
    controller.sendElementEdit()
    try expect(controller.visible.token == nil && model.callJobs.job(taking.job)?.steerText == before && state.canvasElement == keyed
               && model.callNotice == CanvasElementEdit.notSentLine, "a key-like note: nothing sent, the card stays")

    var nowhere = try picked(taking.app)
    nowhere.page = "javascript:alert(1)"
    state.canvasElement = nowhere
    model.showCallNotice("-")
    controller.sendElementEdit()
    try expect(controller.visible.token == nil && model.callJobs.job(taking.job)?.steerText == before && state.canvasElement == nowhere
               && model.callNotice == CanvasElementEdit.notSentLine, "no address: nothing sent, the card stays")

    func sent(_ edit: CanvasElementEdit, _ what: String) throws -> String {
        controller.liveFrame.elementSendText = nil
        state.canvasElement = edit
        controller.sendElementEdit()
        defer { controller.visibleCancel() }
        guard let text = controller.liveFrame.elementSendText else { throw Failure(note: "\(what): nothing sent (\(model.callNotice ?? "-"))") }
        try expect(state.canvasElement == edit, "\(what): the card stays")
        return text
    }
    let allauth = "MQ:1tAbCd:Xy9_zQ-8kLmNoPqRsTuVwXyZ0123"
    var confirm = try picked(taking.app)
    confirm.page = "http://127.0.0.1:8000/accounts/confirm-email/\(allauth)/"
    let confirmSent = try sent(confirm, "R6 steer, email-confirm link")
    try expect(confirmSent.contains("캔버스에서 http://127.0.0.1:8000 화면") && !["1tAbCd", "Xy9_zQ", "confirm-email", "accounts"].contains { confirmSent.contains($0) },
               "R6 steer: only the origin goes: \(confirmSent.prefix(120))")
    var unknown = try picked(UUID())
    unknown.page = "http://alex:TOKEN5@[::1]:8000/reset-password/9f8e7d6c5b4a39281706f5e4d3c2b1a0?email=a"
    let unknownSent = try sent(unknown, "R6 new job, reset link")
    try expect(unknownSent.contains("캔버스에서 http://[::1]:8000 화면") && !["TOKEN5", "alex", "reset-password", "9f8e7d", "email="].contains { unknownSent.contains($0) },
               "R6 new job: only the origin goes: \(unknownSent.prefix(120))")
    var fallback = try picked(UUID())
    fallback.page = nil
    state.appPreviewsSeen[fallback.app] = URL(string: "https://localhost:443/invite/TOKEN17?k=TOKEN18#TOKEN19")!
    let fallbackSent = try sent(fallback, "R6 fallback address")
    try expect(fallbackSent.contains("캔버스에서 https://localhost 화면") && !["TOKEN17", "TOKEN18", "TOKEN19", "invite", ":443"].contains { fallbackSent.contains($0) },
               "R6 fallback: only the origin goes: \(fallbackSent.prefix(120))")
    var filePage = try picked(taking.app)
    filePage.page = URL(fileURLWithPath: root.appendingPathComponent("TOKEN20/site/index.html").path).absoluteString
    let fileSent = try sent(filePage, "R6 file page")
    try expect(fileSent.contains("캔버스에서 file:// 화면") && !["TOKEN20", "index.html", root.path, "/site"].contains { fileSent.contains($0) },
               "R6 file page: no path goes: \(fileSent.prefix(120))")
    var zoned = try picked(taking.app)
    zoned.page = "http://[fe80::1%25en0]:5173/x"
    controller.liveFrame.elementSendText = nil
    state.canvasElement = zoned
    model.showCallNotice("-")
    controller.sendElementEdit()
    try expect(controller.visible.token == nil && controller.liveFrame.elementSendText == nil && state.canvasElement == zoned
               && model.callNotice == CanvasElementEdit.notSentLine, "R6 zoned IPv6 host: nothing sent, the card stays")
    state.appPreviewsSeen[fallback.app] = nil

    let other = TaskRecord(id: UUID(), kind: .codex, title: "차", prompt: "차", target: "Codex", status: .running) // copy:fixture
    let first = model.tasks.first { $0.id == taking.app }!, address = URL(string: "http://127.0.0.1:5173/")!
    let shot = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(count: 4) as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    controller.liveFrame.open(first, seen: address, state: state)
    let edited = try picked(taking.app)
    state.canvasElement = edited
    state.canvasElementImage = shot
    controller.liveFrame.open(other, seen: address, state: state)
    try expect(state.liveApp == other.id && state.canvasElement == nil, "another frame opened: its page shows, the edited card leaves the screen")
    controller.liveFrame.open(first, seen: address, state: state)
    try expect(state.liveApp == taking.app && kept(edited) && state.canvasElementImage === shot, "the first frame again: the card is back with the same edits, note and picture")
    controller.liveFrame.close()
    controller.liveFrame.open(first, seen: address, state: state)
    try expect(kept(edited), "the frame closed and opened again: the card is back")

    controller.liveApp(.dismissElement)
    try expect(state.canvasElement == nil && state.canvasElementImage == nil, "✕ clears the card")
    controller.liveFrame.open(other, seen: address, state: state)
    controller.liveFrame.open(first, seen: address, state: state)
    try expect(state.canvasElement == nil, "after ✕ the card stays gone when its frame opens again")
    controller.liveFrame.close()
    print("DARVIS_ELEMENT_SEND_CHECK_OK")
}
