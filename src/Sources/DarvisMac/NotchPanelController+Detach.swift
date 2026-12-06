import AppKit
import DarvisUI

extension NotchPanelController {
    var conversationPageShown: Bool {
        guard let model else { return false }
        return !showsOverview && !model.showSettings && !model.showMemos && !model.showWorkPlan && !model.showCodexPrompt
    }

    var isDetached: Bool { detached?.isOpen == true }

    func detach(pointer: CGPoint? = nil) {
        guard let model, conversationPageShown, !model.isSendingCodexPrompt else { return }
        tearStart = nil
        let window = detached ?? {
            let made = DetachedConversationController(model: model)
            made.onDock = { [weak self] id in self?.dock(selecting: id) }
            made.onOpenDasks = { [weak self] id in self?.onOpenDasks?(id) }
            made.onOpenGoals = { [weak self] id in self?.onOpenGoals?(id) }
            detached = made
            return made
        }()
        let screen = panel?.screen
        if isExpanded { collapse() }
        handedTaskID = selectedTaskID
        window.open(selectedTaskID: selectedTaskID, pointer: pointer, on: screen)
    }

    func dock(selecting id: UUID?) {
        if let id { selectedTaskID = id }
        showsOverview = false
        model?.showSettings = false
        model?.showMemos = false
        expand()
    }

    func routesToDetached() -> Bool {
        guard isDetached, conversationPageShown, let detached else { return false }
        if let selectedTaskID, selectedTaskID != handedTaskID {
            detached.selectedTaskID = selectedTaskID
            handedTaskID = selectedTaskID
        }
        detached.focus()
        return true
    }

    func tearPressed(at point: CGPoint) {
        tearStart = nil
        guard isVisible, isExpanded, !choreographing, conversationPageShown, panel?.attachedSheet == nil, let hosting else { return }
        let shell = hosting.clickRegion.shellRect
        let header = CGRect(x: shell.minX, y: shell.minY + headerTop, width: shell.width, height: headerRowHeight)
        guard header.contains(point) else { return }
        let talk = CGPoint(x: shell.minX + DarvisPanelHeader.characterCenter.x, y: header.midY)
        let reach = DarvisTarget.minimum / 2 + DarvisSpace.tight.value
        guard abs(point.x - talk.x) > reach || abs(point.y - talk.y) > reach else { return }
        let rightReserved = DarvisPanelHeader.rightWingReservedWidth(
            hasCall: model?.onCall != nil && model?.callLive != true,
            recordingThought: model?.onThoughtRecord != nil && model?.isRecordingThought == true
        )
        guard point.x < shell.maxX - rightReserved else { return }
        tearStart = NSEvent.mouseLocation
    }

    func tearDragged() {
        guard let start = tearStart else { return }
        let pointer = NSEvent.mouseLocation
        guard start.y - pointer.y >= DetachedConversationDock.tearDistance else { return }
        detach(pointer: pointer)
    }
}
