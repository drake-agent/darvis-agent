import Foundation
import DarvisCore

extension ComputerControl {
    static func snapshotKey(for app: MomentApp) -> String {
        "\(app.bundleID):\(app.pid ?? 0)"
    }

    func storeAXSnapshot(_ walk: AppWindowElements, listed: [UIElementInfo]) {
        let key = Self.snapshotKey(for: walk.app)
        lock.withLock {
            if axSnapshots.count >= 16, axSnapshots[key] == nil, let oldest = axSnapshots.keys.first {
                axSnapshots.removeValue(forKey: oldest)
            }
            axSnapshots[key] = AXSnapshotRecord(walk: walk, listed: listed)
        }
    }

    func previousAXSnapshot(for app: MomentApp) -> AXSnapshotRecord? {
        lock.withLock { axSnapshots[Self.snapshotKey(for: app)] }
    }

    func storedAXSnapshot(matchingApp name: String?) -> AXSnapshotRecord? {
        lock.withLock {
            if let name, !name.isEmpty {
                let wanted = name.lowercased().replacingOccurrences(of: " ", with: "")
                func norm(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "") }
                if let exact = axSnapshots.values.first(where: { norm($0.walk.app.bundleID) == wanted || norm($0.walk.app.name) == wanted }) {
                    return exact
                }
                return axSnapshots.values.first(where: { norm($0.walk.app.name).contains(wanted) })
            }
            return axSnapshots.values.first(where: { $0.walk.fromFront }) ?? axSnapshots.values.first
        }
    }

    func performBackgroundAX(_ call: ComputerCall, presence: any MacPresenceDriver, confirm: Confirm?, window: TimeInterval,
                             owner: ScreenWorkOwner, checkStop: () throws -> Void, checkLease: (Int) throws -> Void,
                             stillAllowed: @escaping @Sendable () -> Bool) async throws -> Outcome {
        switch call {
        case .listElementsDiff(let app):
            guard await presence.accessibilityTrusted() else { return Outcome(Self.accessibilityMissing, success: false) }
            guard let found = await presence.windowElements(app: app, limit: MacPresence.listLimit) else {
                return Outcome(app.map { "\($0) 앱의 창을 찾지 못했어요." } ?? "맨 앞 창을 찾지 못했어요.", success: false)
            }
            guard !MomentContext.isBlocked(found.app) else { return Outcome("\(found.app.name) 앱의 내용은 다루지 않아요.", success: false) }
            let listed = Array(found.elements.filter { MacPresence.isListed($0.role) }.prefix(MacPresence.listLimit))
            let previous = previousAXSnapshot(for: found.app)
            storeAXSnapshot(found, listed: listed)
            guard let previous, previous.walk.isSameWindow(as: found) else {
                guard !listed.isEmpty else {
                    return Outcome("\(found.app.name) 창에서 누를 수 있는 요소를 찾지 못했어요.", success: false)
                }
                return Outcome("\(found.app.name) 창 첫 스냅샷 요소 \(listed.count)개예요(번호 · 역할 · 이름).\n" + MacPresence.describe(listed))
            }
            let diff = MacPresence.diff(previous: previous.listed, current: listed)
            if diff.isEmpty {
                return Outcome("\(found.app.name) 창 요소 변경 없음(총 \(listed.count)개).")
            }
            if diff.exceedsSummaryLimit() {
                return Outcome("\(found.app.name) 창 요소 다수 변경(총 \(listed.count)개, 전체 목록):\n" + MacPresence.describe(listed))
            }
            return Outcome("\(found.app.name) 창 요소 변화:\n" + diff.summary())

        case .pressElementBackground(let app, let index, let role, let title, let wantDiff):
            guard await presence.accessibilityTrusted() else { return Outcome(Self.accessibilityMissing, success: false) }
            let found: AppWindowElements
            let beforeListed: [UIElementInfo]
            if let index {
                guard let snapshot = storedAXSnapshot(matchingApp: app) else {
                    return Outcome("이전에 list_elements로 본 [#\(index)] 요소가 없어요. 먼저 list_elements를 호출하세요.", success: false)
                }
                found = snapshot.walk
                beforeListed = snapshot.listed
            } else {
                guard let walked = await presence.windowElements(app: app, limit: 600) else {
                    return Outcome(app.map { "\($0) 앱의 창을 찾지 못했어요." } ?? "맨 앞 창을 찾지 못했어요.", success: false)
                }
                found = walked
                beforeListed = Array(walked.elements.filter { MacPresence.isListed($0.role) }.prefix(MacPresence.listLimit))
            }
            guard !MomentContext.isBlocked(found.app) else { return Outcome("\(found.app.name) 앱의 버튼은 누르지 않아요.", success: false) }
            guard let element = MacPresence.matchElement(found.elements, role: role, title: title, index: index) else {
                let targetLabel = title ?? index.map { "#\($0)" } ?? "(미지정)"
                let titles = MacPresence.pressableTitles(found.elements)
                return Outcome("'\(targetLabel)'을(를) \(found.app.name) 창에서 찾지 못했어요. list_elements로 다시 보세요." + (titles.isEmpty ? "" : " 누를 수 있는 것: " + titles.joined(separator: ", ")),
                               success: false)
            }
            guard element.enabled else { return Outcome("'\(MacPresence.safeElementTitle(element))'은(는) 지금 꺼져 있어 누를 수 없어요.", success: false) }
            if let refused = Self.pressRefusal(element, in: found) { return Outcome(refused, success: false) }
            let sends = Self.isSendControl([ComputerElement(role: element.role, texts: element.allTexts)])
            let safeGateTitle = MacPresence.safeElementTitle(element)
            let isMaskedTitle = element.title == SecretText.Strict.hiddenLine || safeGateTitle == SecretText.Strict.hiddenLine
            if MacPresence.needsApproval(element) || sends,
               let refused = try await gate("앱 버튼 누르기: \(found.app.name) · \(CallApproval.gateText(safeGateTitle))", confirm: confirm, window: window,
                                            owner: owner,
                                            standing: isMaskedTitle ? nil : CallApproval.binding(action: "press", bundleID: found.app.bundleID, label: element.title),
                                            irreversible: ConversationToolCatalog.irreversibleMark("press_element", gated: sends)) {
                return refused
            }
            let lease = try await takeLease(owner, checkStop: checkStop)
            if let refused = lease.refusal { return refused }
            if CallApproval.isGenericConfirm(element.allTexts.joined(separator: " ")) {
                try checkStop()
                guard let again = await presence.windowElements(app: app, limit: 600), again.app == found.app,
                      Self.pressRefusal(element, in: again) == nil else { return Outcome(Self.outboundRefused, success: false) }
            }
            try checkStop()
            try checkLease(lease.epoch)
            let target = ElementTarget(token: found.token, app: found.app, element: element, requireFront: found.fromFront, handle: found.handle)
            let screenLease = screenLease, epoch = lease.epoch
            let pressed = await presence.press(target, allowed: { stillAllowed() && screenLease.isCurrent(owner, epoch: epoch) })
            screenLease.touch(owner)
            let safeLabel = MacPresence.safeElementTitle(element)
            switch pressed {
            case .pressed:
                var message = "\(found.app.name)에서 '\(safeLabel)'을(를) 눌렀어요."
                if wantDiff {
                    message += await postActionDiffSuffix(app: app, beforeWalk: found, before: beforeListed, presence: presence)
                }
                return Outcome(message)
            case .stopped: throw DarvisError.unsupported(Self.stopped)
            case .changed: return Outcome("앱이나 창이 바뀌어 '\(safeLabel)'을(를) 누르지 않았어요. list_elements로 다시 보세요.", success: false)
            case .failed: return Outcome("'\(safeLabel)'을(를) 누르지 못했어요. 화면이 바뀌었으면 list_elements로 다시 보세요.", success: false)
            }

        case .setElementValue(let app, let index, let role, let title, let text, let wantDiff):
            guard await presence.accessibilityTrusted() else { return Outcome(Self.accessibilityMissing, success: false) }
            guard text.rangeOfCharacter(from: .controlCharacters) == nil,
                  text.rangeOfCharacter(from: .newlines) == nil else {
                return Outcome("줄바꿈이나 제어 문자는 직접 입력하지 않아요.", success: false)
            }
            guard !SecretText.containsCredentials(text) else {
                return Outcome("비밀번호나 인증키로 보이는 내용은 입력하지 않아요.", success: false)
            }
            let found: AppWindowElements
            let beforeListed: [UIElementInfo]
            if let index {
                guard let snapshot = storedAXSnapshot(matchingApp: app) else {
                    return Outcome("이전에 list_elements로 본 [#\(index)] 입력 칸이 없어요. 먼저 list_elements를 호출하세요.", success: false)
                }
                found = snapshot.walk
                beforeListed = snapshot.listed
            } else {
                guard let walked = await presence.windowElements(app: app, limit: 600) else {
                    return Outcome(app.map { "\($0) 앱의 창을 찾지 못했어요." } ?? "맨 앞 창을 찾지 못했어요.", success: false)
                }
                found = walked
                beforeListed = Array(walked.elements.filter { MacPresence.isListed($0.role) }.prefix(MacPresence.listLimit))
            }
            guard !MomentContext.isBlocked(found.app) else { return Outcome("\(found.app.name) 앱에는 입력하지 않아요.", success: false) }
            let element: UIElementInfo
            switch MacPresence.matchField(found.elements, role: role, title: title, index: index) {
            case .secure:
                return Outcome("비밀번호 칸에는 입력하지 않아요.", success: false)
            case .notFound:
                let hints = MacPresence.editableFieldHints(found.elements)
                let wanted = title ?? index.map { "#\($0)" } ?? "입력 칸"
                return Outcome("\(found.app.name) 창에서 '\(wanted)' 입력 칸을 찾지 못했어요. list_elements로 다시 보세요." + (hints.isEmpty ? "" : " 입력 가능한 칸: " + hints.joined(separator: ", ")),
                               success: false)
            case .matched(let matched):
                element = matched
            }
            guard element.enabled else {
                let label = element.title.isEmpty ? "#\(element.id)" : MacPresence.safeElementTitle(element)
                return Outcome("'\(label)' 입력 칸이 꺼져 있어 입력할 수 없어요.", success: false)
            }
            let label = element.title.isEmpty ? "#\(element.id)" : MacPresence.safeElementTitle(element)
            if let refused = try await gate("앱 입력 칸 채우기: \(found.app.name) · \(CallApproval.gateText(label))",
                                            confirm: confirm, window: window, owner: owner, standing: nil,
                                            irreversible: ConversationToolCatalog.irreversibleMark("set_element_value", gated: true)) {
                return refused
            }
            let lease = try await takeLease(owner, checkStop: checkStop)
            if let refused = lease.refusal { return refused }
            try checkStop()
            try checkLease(lease.epoch)
            let target = ElementTarget(token: found.token, app: found.app, element: element, requireFront: found.fromFront, handle: found.handle)
            let screenLease = screenLease, epoch = lease.epoch
            let written = await presence.setValue(target, text: text, allowed: { stillAllowed() && screenLease.isCurrent(owner, epoch: epoch) })
            screenLease.touch(owner)
            switch written {
            case .written:
                let preview = text.count > 120 ? String(text.prefix(120)) + "…" : text
                var message = "\(found.app.name)의 '\(label)' 칸에 백그라운드로 입력했어요: \(preview)"
                if wantDiff {
                    message += await postActionDiffSuffix(app: app, beforeWalk: found, before: beforeListed, presence: presence)
                }
                return Outcome(message)
            case .secureRefused:
                return Outcome("비밀번호 칸에는 입력하지 않아요.", success: false)
            case .stopped:
                throw DarvisError.unsupported(Self.stopped)
            case .changed:
                return Outcome("앱이나 창이 바뀌어 '\(label)' 칸에 입력하지 않았어요. list_elements로 다시 보세요.", success: false)
            case .failed:
                return Outcome("'\(label)' 칸에 백그라운드 입력을 적용하지 못했어요. 캔버스나 커스텀 에디터이면 click과 type_text를 쓰세요.", success: false)
            }

        case .waitForElement(let app, let text, let title, let role, let enabled, let timeoutSeconds):
            guard await presence.accessibilityTrusted() else { return Outcome(Self.accessibilityMissing, success: false) }
            let clamped = min(max(timeoutSeconds, 0.2), 15.0)
            let deadline = Deadline(seconds: clamped)
            let startedAt = ContinuousClock.now
            while true {
                try checkStop()
                guard !deadline.expired else {
                    let target = app ?? "맨 앞 앱"
                    return Outcome("\(target) 창에서 \(String(format: "%.1f", clamped))초 안에 원하는 상태를 찾지 못했어요.", success: false)
                }
                if let found = await presence.windowElements(app: app, limit: 600, deadline: deadline) {
                    try checkStop()
                    guard !deadline.expired else {
                        let target = app ?? "맨 앞 앱"
                        return Outcome("\(target) 창에서 \(String(format: "%.1f", clamped))초 안에 원하는 상태를 찾지 못했어요.", success: false)
                    }
                    guard !MomentContext.isBlocked(found.app) else {
                        return Outcome("\(found.app.name) 앱의 내용은 다루지 않아요.", success: false)
                    }
                    if MacPresence.matchesWait(found, text: text, title: title, role: role, enabled: enabled) {
                        let listed = Array(found.elements.filter { MacPresence.isListed($0.role) }.prefix(MacPresence.listLimit))
                        let previous = previousAXSnapshot(for: found.app)
                        storeAXSnapshot(found, listed: listed)
                        let elapsed = ContinuousClock.now - startedAt
                        let ms = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
                        var message = "\(found.app.name) 창에서 조건이 충족됐어요(\(ms)ms)."
                        if let previous, previous.walk.isSameWindow(as: found) {
                            let diff = MacPresence.diff(previous: previous.listed, current: listed)
                            if diff.exceedsSummaryLimit() {
                                message += "\n변화(전체 목록):\n" + MacPresence.describe(listed)
                            } else if !diff.isEmpty {
                                message += "\n변화:\n" + diff.summary()
                            }
                        }
                        return Outcome(message)
                    }
                }
                try checkStop()
                let remaining = deadline.remainingSeconds
                if remaining <= 0 {
                    let target = app ?? "맨 앞 앱"
                    return Outcome("\(target) 창에서 \(String(format: "%.1f", clamped))초 안에 원하는 상태를 찾지 못했어요.", success: false)
                }
                let waitStep = min(remaining, Double(waitPollInterval.components.seconds) + Double(waitPollInterval.components.attoseconds) / 1e18)
                try await Task.sleep(for: .milliseconds(max(1, Int((waitStep * 1_000).rounded()))))
            }

        default:
            throw DarvisError.invalidRequest
        }
    }

    private func postActionDiffSuffix(app: String?, beforeWalk: AppWindowElements, before: [UIElementInfo],
                                      presence: any MacPresenceDriver) async -> String {
        guard let after = await presence.windowElements(app: app, limit: MacPresence.listLimit),
              after.app == beforeWalk.app else { return "" }
        let afterListed = Array(after.elements.filter { MacPresence.isListed($0.role) }.prefix(MacPresence.listLimit))
        storeAXSnapshot(after, listed: afterListed)
        guard beforeWalk.isSameWindow(as: after) else {
            return "\n창이 바뀌었어요. list_elements로 새 창을 확인하세요."
        }
        let diff = MacPresence.diff(previous: before, current: afterListed)
        if diff.isEmpty { return "\n변화: 없음" }
        if diff.exceedsSummaryLimit() { return "\n변화(전체 목록):\n" + MacPresence.describe(afterListed) }
        return "\n변화:\n" + diff.summary()
    }
}
