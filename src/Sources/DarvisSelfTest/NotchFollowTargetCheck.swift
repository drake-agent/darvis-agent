import Foundation
import DarvisCore
import DarvisUI

@MainActor func notchFollowTargetCheck() throws {
    let model = DarvisViewModel()
    model.loadPreview("conversation-context")
    guard model.tasks.count == 2, let recent = model.composerContextTask, let older = model.tasks.first(where: { $0.id != recent.id })
    else { throw CheckError.failed("NF setup: two plain conversations with the recent one continued") }

    try require(model.notchFollowUpLineTask(shownTaskID: recent.id) == nil,
                "NF-1 the notch shows the conversation the composer continues: no 이어서 line")
    try require(model.notchFollowUpLineTask(shownTaskID: older.id)?.id == recent.id,
                "NF-2 swiped back to the older 회의 준비 answer: the line names the recent conversation the next message goes to")
    try require(model.notchFollowUpLineTask(shownTaskID: nil) == nil,
                "NF-3 the notch lists the whole timeline (nothing focused): no line")

    guard let index = model.tasks.firstIndex(where: { $0.id == recent.id }) else { throw CheckError.failed("NF setup: recent task") }
    model.tasks[index].agentConversation = true
    try require(model.notchFollowUpLineTask(shownTaskID: recent.id)?.id == recent.id,
                "NF-4 an agent conversation keeps its line even while it is on screen")
    try require(model.notchFollowUpLineTask(shownTaskID: older.id)?.id == recent.id,
                "NF-5 an agent conversation keeps its line while another answer is on screen")
    print("NOTCH_FOLLOW_TARGET_OK")
}
