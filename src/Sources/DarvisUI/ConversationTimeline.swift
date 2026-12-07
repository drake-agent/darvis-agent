import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct PhoneKeyboardDismissal: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        #if os(iOS)
        if active {
            content
                .scrollBounceBehavior(.always)
                .simultaneousGesture(TapGesture().onEnded { PhoneKeyboard.dismiss() })
        } else {
            content.scrollBounceBehavior(.basedOnSize)
        }
        #else
        content.scrollBounceBehavior(.basedOnSize)
        #endif
    }
}

struct DecisionScroll: ViewModifier {
    let proxy: ScrollViewProxy
    let token: String?
    let taskID: UUID?
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content.task(id: token) {
            guard token != nil, let taskID else { return }
            try? await Task.sleep(for: .milliseconds(120))
            let jump = { proxy.scrollTo(DarvisConversationView.decisionAnchor(taskID), anchor: .top) }
            if reduceMotion { jump() } else { withAnimation(.easeOut(duration: 0.22), jump) }
        }
    }
}

package enum TimelineItem: Identifiable {
    case message(ConversationMessage)
    case work(TaskRecord)
    case chat(PhoneChatCard)

    package static func timeline(messages: [ConversationMessage], tasks: [TaskRecord], since: Date?) -> [TimelineItem] {
        var sawNaN = false
        var shownMessages: [ConversationMessage] = [], messageTimes: [Double] = []
        for message in messages where message.role != .assistant {
            let time = message.createdAt.timeIntervalSinceReferenceDate
            guard since.map({ message.createdAt >= $0 }) ?? true else { continue }
            sawNaN = sawNaN || time.isNaN
            shownMessages.append(message); messageTimes.append(time)
        }
        var shownTasks: [Int32] = [], taskTimes: [Double] = []
        shownTasks.reserveCapacity(tasks.count); taskTimes.reserveCapacity(tasks.count)
        for index in tasks.indices {
            let time = tasks[index].createdAt.timeIntervalSinceReferenceDate
            guard since.map({ tasks[index].createdAt >= $0 }) ?? true else { continue }
            sawNaN = sawNaN || time.isNaN
            shownTasks.append(Int32(truncatingIfNeeded: index)); taskTimes.append(time)
        }
        var rows: [TimelineItem] = []
        rows.reserveCapacity(shownMessages.count + shownTasks.count)
        if !sawNaN, TaskOrder.isOrdered(messageTimes), TaskOrder.isOrdered(taskTimes), tasks.count <= Int(Int32.max) {
            var message = 0, task = 0
            while message < shownMessages.count || task < shownTasks.count {
                if task == shownTasks.count || (message < shownMessages.count && !(taskTimes[task] < messageTimes[message])) {
                    rows.append(.message(shownMessages[message])); message += 1
                } else {
                    rows.append(.work(tasks[Int(shownTasks[task])])); task += 1
                }
            }
            return rows
        }
        rows += shownMessages.map(TimelineItem.message)
        rows += shownTasks.map { .work(tasks[Int($0)]) }
        let times = messageTimes + taskTimes
        guard sawNaN else { return TaskOrder.ordered(rows, keys: times) }
        let firstTask = shownMessages.count
        return times.indices.sorted { left, right in
            if times[left] != times[right] { return times[left] < times[right] }
            return (left < firstTask ? 0 : 1) < (right < firstTask ? 0 : 1)
        }.map { rows[$0] }
    }

    package static func conversationChain(ending task: TaskRecord, in tasks: [TaskRecord], limit: Int = 30) -> [TaskRecord] {
        func chains(_ record: TaskRecord) -> Bool { record.kind == .conversation || record.agentConversation == true }
        guard chains(task) else { return [task] }
        var chain = [task], seen: Set<UUID> = [task.id], current = task
        while chain.count < limit, let parentID = current.parentTaskID, seen.insert(parentID).inserted,
              let parent = tasks.first(where: { $0.id == parentID }), chains(parent) {
            chain.append(parent)
            current = parent
        }
        return chain.reversed()
    }

    package static func focused(_ task: TaskRecord, in tasks: [TaskRecord]) -> [TimelineItem] {
        let chain = conversationChain(ending: task, in: tasks)
        return chain.flatMap { turn -> [TimelineItem] in
            let asked: [TimelineItem] = chain.count > 1
                ? turn.messages.first(where: { $0.role == .user }).map { [.message($0)] } ?? [] : []
            return asked + [.work(turn)] + turn.messages.filter { $0.role == .system }.map(TimelineItem.message)
        }
    }

    package static func showsReport(_ messageID: UUID, currentTaskID: UUID?, in tasks: [TaskRecord]) -> Bool {
        guard let currentTaskID, let current = tasks.first(where: { $0.id == currentTaskID }) else { return false }
        return current.messages.contains { $0.role == .system && $0.id == messageID }
    }

    package static func inserting(_ cards: [PhoneChatCard], into rows: [TimelineItem], since: Date?) -> [TimelineItem] {
        guard !cards.isEmpty else { return rows }
        var result = rows
        for card in cards.sorted(by: { $0.date < $1.date }) where since.map({ card.date >= $0 }) ?? true {
            let index = result.lastIndex { $0.date <= card.date }.map { $0 + 1 } ?? 0
            result.insert(.chat(card), at: index)
        }
        return result
    }

    package var id: UUID {
        switch self {
        case .message(let message): return message.id
        case .work(let task): return task.id
        case .chat(let card): return card.id
        }
    }

    package var date: Date {
        switch self {
        case .message(let message): return message.createdAt
        case .work(let task): return task.createdAt
        case .chat(let card): return card.date
        }
    }

    package var sortRank: Int {
        switch self {
        case .message: return 0
        case .work: return 1
        case .chat: return 2
        }
    }
}
