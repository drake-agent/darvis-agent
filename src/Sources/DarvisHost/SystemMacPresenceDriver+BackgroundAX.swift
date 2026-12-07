#if os(macOS)
import AppKit
import ApplicationServices
import DarvisCore

extension SystemMacPresenceDriver {
    private final class OnceBox<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?
        private var timer: DispatchSourceTimer?
        private var workItem: DispatchWorkItem?
        private var finished = false

        init(_ continuation: CheckedContinuation<T, Never>) {
            self.continuation = continuation
        }

        func attach(workItem: DispatchWorkItem, timer: DispatchSourceTimer?) {
            let done: Bool = lock.withLock {
                if finished { return true }
                self.workItem = workItem
                self.timer = timer
                return false
            }
            if done {
                workItem.cancel()
                timer?.cancel()
            }
        }

        func resolve(_ value: T) {
            let (cont, item, source): (CheckedContinuation<T, Never>?, DispatchWorkItem?, DispatchSourceTimer?) = lock.withLock {
                guard !finished else { return (nil, nil, nil) }
                finished = true
                let c = continuation; continuation = nil
                let i = workItem; workItem = nil
                let t = timer; timer = nil
                return (c, i, t)
            }
            item?.cancel()
            source?.cancel()
            cont?.resume(returning: value)
        }

        var isFinished: Bool { lock.withLock { finished } }
    }

    private final class CancelSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var handler: (@Sendable () -> Void)?

        func cancel() {
            let cb: (@Sendable () -> Void)? = lock.withLock {
                guard !cancelled else { return nil }
                cancelled = true
                let h = handler; handler = nil
                return h
            }
            cb?()
        }

        func onCancel(_ block: @escaping @Sendable () -> Void) {
            let fireNow: Bool = lock.withLock {
                if cancelled { return true }
                handler = block
                return false
            }
            if fireNow { block() }
        }
    }

    package enum QueueResult<T: Sendable>: Sendable {
        case value(T)
        case timedOut
        case cancelled
    }

    package func onQueue<T: Sendable>(deadline: Deadline?, _ work: @escaping @Sendable () -> T) async -> QueueResult<T> {
        if Task.isCancelled { return .cancelled }
        if let deadline, deadline.expired { return .timedOut }
        let signal = CancelSignal()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<QueueResult<T>, Never>) in
                let box = OnceBox(continuation)
                signal.onCancel { box.resolve(.cancelled) }
                let workItem = DispatchWorkItem {
                    if box.isFinished { return }
                    if let deadline, deadline.expired {
                        box.resolve(.timedOut)
                        return
                    }
                    let value = work()
                    if box.isFinished { return }
                    if let deadline, deadline.expired {
                        box.resolve(.timedOut)
                        return
                    }
                    box.resolve(.value(value))
                }
                var timer: DispatchSourceTimer?
                if let deadline {
                    let remaining = deadline.remainingSeconds
                    if remaining <= 0 {
                        box.resolve(.timedOut)
                        return
                    }
                    let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
                    source.schedule(deadline: .now() + remaining)
                    source.setEventHandler { box.resolve(.timedOut) }
                    timer = source
                }
                box.attach(workItem: workItem, timer: timer)
                timer?.resume()
                queue.async(execute: workItem)
            }
        } onCancel: {
            signal.cancel()
        }
    }

    static func primaryWindow(of root: AXUIElement, reader: inout AXReader) -> AXUIElement? {
        if let focused: AXUIElement = reader.get(root, kAXFocusedWindowAttribute) { return focused }
        if let main: AXUIElement = reader.get(root, kAXMainWindowAttribute) { return main }
        guard let windows: [AXUIElement] = reader.get(root, kAXWindowsAttribute) else { return nil }
        for window in windows {
            if (reader.get(window, kAXMinimizedAttribute) as Bool?) == false { return window }
        }
        return nil
    }

    public func setValue(_ target: ElementTarget, text: String, allowed: @escaping @Sendable () -> Bool) async -> SetValueResult {
        let gate = AppLaunchGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<SetValueResult, Never>) in
                queue.async {
                    switch Self.verifiedEditableField(target) {
                    case .secure:
                        continuation.resume(returning: .secureRefused)
                        return
                    case .changed:
                        continuation.resume(returning: .changed)
                        return
                    case .unwritable:
                        continuation.resume(returning: .failed)
                        return
                    case .ready(let element, let method):
                        var result = SetValueResult.stopped
                        _ = gate.dispatch {
                            guard allowed() else { return }
                            guard Self.identityHolds(target) else { result = .changed; return }
                            result = Self.writeTextOnce(text, to: element, method: method)
                        }
                        continuation.resume(returning: result)
                    }
                }
            }
        } onCancel: { _ = gate.cancel() }
    }

    private enum VerifiedField {
        case ready(AXUIElement, AXWriteMethod)
        case secure
        case changed
        case unwritable
    }

    private static func verifiedEditableField(_ target: ElementTarget) -> VerifiedField {
        guard let walk = target.handle as? Walk, let pid = target.app.pid, walk.pid == pid, walk.bundleID == target.app.bundleID,
              let entry = walk.found.first(where: { $0.info.id == target.element.id }), entry.info == target.element,
              identityHolds(target) else { return .changed }
        let element = entry.element
        var reader = AXReader(budget: 1)
        let root = AXUIElementCreateApplication(pid)
        guard let window = Self.primaryWindow(of: root, reader: &reader),
              CFEqual(window, walk.window),
              let own: AXUIElement = reader.get(element, kAXWindowAttribute), CFEqual(own, walk.window) else { return .changed }
        let (roleErr, roleRaw) = reader.copy(element, kAXRoleAttribute)
        guard roleErr == .success, let role = roleRaw as? String else { return .changed }
        if role == "AXSecureTextField" { return .secure }
        let (subroleErr, subroleRaw) = reader.copy(element, kAXSubroleAttribute)
        switch subroleErr {
        case .success:
            if (subroleRaw as? String) == "AXSecureTextField" { return .secure }
        case .noValue, .attributeUnsupported:
            break
        default:
            return .changed
        }
        let liveTexts = Self.texts(of: element, reader: &reader)
        guard role == target.element.role, MacPresence.isEditableField(role),
              Self.safeWalkTitle(from: liveTexts) == target.element.title,
              liveTexts == target.element.texts,
              reader.get(element, kAXEnabledAttribute) as Bool? == true else { return .changed }
        let (hiddenError, hiddenValue) = reader.copy(element, "AXHidden")
        switch hiddenError {
        case .success: guard (hiddenValue as? Bool) == false else { return .changed }
        case .noValue, .attributeUnsupported: break
        default: return .changed
        }
        guard reader.arm(element) else { return .changed }
        var valueSettable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &valueSettable) == .success,
           valueSettable.boolValue {
            return .ready(element, .axValue)
        }
        guard reader.arm(element) else { return .changed }
        var selectedSettable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &selectedSettable) == .success,
           selectedSettable.boolValue {
            return .ready(element, .selectedText)
        }
        return .unwritable
    }

    private static func writeTextOnce(_ text: String, to element: AXUIElement, method: AXWriteMethod) -> SetValueResult {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        let attribute: String = method == .axValue ? kAXValueAttribute : kAXSelectedTextAttribute
        return AXUIElementSetAttributeValue(element, attribute as CFString, text as CFString) == .success
            ? .written(method)
            : .failed
    }
}
#endif
