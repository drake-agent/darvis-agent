import AppKit
import DarvisCore
import DarvisUI

extension CallWindowController {
    func loadLiveApp() {
        liveFrame.close()
        state.onOpenApp = { [weak self] id in
            guard let self, let task = model?.tasks.first(where: { $0.id == id }) else { return }
            liveFrame.open(task, seen: state.appPreviewsSeen[id], state: state)
        }
        state.liveAppView = { [weak self] id in self?.liveFrame.view(for: id) }
        state.onLiveApp = { [weak self] action in self?.liveApp(action) }
    }

    func liveApp(_ action: CanvasLiveAppAction) {
        switch action {
        case .open(let id):
            state.onOpenApp?(id)
        case .close:
            liveFrame.close()
        case .window(let id):
            if let task = model?.tasks.first(where: { $0.id == id }) { AppPreviewWindow.show(task, seen: state.appPreviewsSeen[id]) }
        case .pick(let on):
            if on, state.canvasElement?.isEmpty == false { model?.showCallNotice(Self.closeCardFirstLine); return }
            liveFrame.setPicking(on)
        case .edit(let key, let value):
            guard var edit = state.canvasElement else { return }
            if edit.set(key, value) {
                state.canvasElementRefused = state.canvasElementRefused == key ? nil : state.canvasElementRefused
                state.canvasElement = edit
                liveFrame.apply(edit)
            } else {
                state.canvasElementRefused = key
            }
        case .note(let text):
            state.canvasElement?.note = String(text.prefix(CanvasElementEdit.noteLimit))
        case .reset:
            guard var edit = state.canvasElement else { return }
            edit.edits = [:]
            state.canvasElement = edit
            state.canvasElementRefused = nil
            liveFrame.apply(edit)
        case .send:
            sendElementEdit()
        case .dismissElement:
            if let app = state.canvasElement?.app { liveFrame.dropCard(of: app) }
            state.canvasElement = nil
            state.canvasElementImage = nil
            state.canvasElementRefused = nil
        }
    }

    static let closeCardFirstLine = "요소 카드 ✕로 닫고 고르기"

    func sendElementEdit() {
        guard let edit = state.canvasElement, !edit.isEmpty,
              let url = edit.page.flatMap(URL.init(string:)) ?? liveFrame.url ?? state.appPreviewsSeen[edit.app] else { return }
        guard let text = edit.prompt(page: url, english: ReplyLanguage.isEnglish(edit.note)) else {
            model?.showCallNotice(CanvasElementEdit.notSentLine)
            return
        }
        let words = edit.note.isEmpty ? "요소 · \(edit.tag) 변경 \(edit.changeLines.count)개" : edit.note // copy:prompt
        let riding = canvasRiding, pictures = redlinePictures
        canvasRiding = []
        redlinePictures = []
        liveFrame.sendingElement = true
        defer {
            canvasRiding = riding
            redlinePictures = pictures
            liveFrame.sendingElement = false
        }
        let node = "app-\(edit.app)"
        if let job = canvasJob(node), let model {
            addChip(node, "\(job)번에 이어서")
            recap?.add(.user, text)
            ensureDesk()
            let jobs = model.callJobs.snapshots(activeOnly: false)
            var send = CallVisible.makeSend(kind: .steer(jobID: job, text: words), jobs: jobs, nextID: job, say: CanvasMark.say(job: job))
            send.kind = .steer(jobID: job, text: text)
            presentRoute(send, riskyHeld: true, jobs: jobs, decided: Date())
        } else if let model {
            let selection = model.captureCallJobSelection()
            let draft: CallJobDraft
            do { draft = try model.prepareCallJob(text, selection: selection, addressedText: text) } catch {
                model.showCallNotice(error.localizedDescription)
                return
            }
            recap?.add(.user, text)
            ensureDesk()
            let jobs = model.callJobs.snapshots(activeOnly: false), next = model.callJobs.nextSpokenID
            addChip(node, "새 작업 \(next)번")
            var send = CallVisible.makeSend(kind: .newJob(words), jobs: jobs, nextID: next, say: "\(next)번 새 작업으로 맡길게요", draft: draft) // copy:voice
            send.kind = .newJob(text)
            presentRoute(send, riskyHeld: false, jobs: jobs, decided: Date())
        } else {
            model?.showCallNotice(CanvasElementEdit.notSentLine)
        }
    }

    func escapeLiveApp() -> Bool {
        if state.layout == .canvas, state.canvasBrowser.focusedTileID != nil {
            state.canvasBrowser.focusedTileID = nil
            return true
        }
        guard state.layout == .canvas, state.liveApp != nil else { return false }
        if state.liveAppPicking { liveFrame.setPicking(false) }
        else if state.canvasElement == nil { liveFrame.close() }
        return true
    }
    func liveAppOwnsKeys() -> Bool {
        guard state.layout == .canvas, let window else { return false }
        if canvasBrowser.ownsKeys(in: window) { return true }
        if (state.canvasBrowser.barOpen || state.canvasBrowser.hasContent), window.firstResponder is NSTextView {
            return true
        }
        guard state.liveApp != nil else { return false }
        if liveFrame.ownsKeys(in: window) { return true }
        return state.canvasElement != nil && window.firstResponder is NSTextView
    }
}
