import Foundation
import DarvisCore

public enum AXWriteMethod: String, Sendable, Equatable {
    case axValue = "ax_value"
    case selectedText = "selected_text"
}

public enum SetValueResult: Sendable, Equatable {
    case written(AXWriteMethod)
    case secureRefused
    case changed
    case stopped
    case failed
}

public struct AXTreeDiff: Sendable, Equatable {
    public struct Change: Sendable, Equatable {
        public let before: UIElementInfo
        public let after: UIElementInfo
        public init(before: UIElementInfo, after: UIElementInfo) {
            self.before = before
            self.after = after
        }
    }

    public struct AmbiguousGroup: Sendable, Equatable {
        public let role: String
        public let title: String
        public let previousCount: Int
        public let current: [UIElementInfo]
        public init(role: String, title: String, previousCount: Int, current: [UIElementInfo]) {
            self.role = role
            self.title = title
            self.previousCount = previousCount
            self.current = current
        }
    }

    public let added: [UIElementInfo]
    public let removed: [UIElementInfo]
    public let changed: [Change]
    public let reindexed: [Change]
    public let ambiguousGroups: [AmbiguousGroup]

    public init(added: [UIElementInfo], removed: [UIElementInfo], changed: [Change], reindexed: [Change] = [], ambiguousGroups: [AmbiguousGroup] = []) {
        self.added = added
        self.removed = removed
        self.changed = changed
        self.reindexed = reindexed
        self.ambiguousGroups = ambiguousGroups
    }

    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty && reindexed.isEmpty && ambiguousGroups.isEmpty }
    public var totalChanges: Int { added.count + removed.count + changed.count + reindexed.count + ambiguousGroups.count }
    public func exceedsSummaryLimit(_ limit: Int = 30) -> Bool { totalChanges > limit }

    public func summary(limit: Int = 30) -> String {
        guard !isEmpty else { return "변경 없음" }
        var lines: [String] = []
        for item in added {
            lines.append("+ \(MacPresence.describeOne(item))")
        }
        for change in changed {
            let state = "\(change.before.enabled ? "켜짐" : "꺼짐") → \(change.after.enabled ? "켜짐" : "꺼짐")"
            let name = MacPresence.safeElementTitle(change.after)
            let idNote = change.before.id == change.after.id ? "" : ", 번호 #\(change.before.id)→#\(change.after.id)"
            lines.append("~ [#\(change.after.id)] \(String(change.after.role.dropFirst(2))) · \(name) (\(state)\(idNote))")
        }
        for move in reindexed {
            let name = MacPresence.safeElementTitle(move.after)
            lines.append("~ [#\(move.after.id)] \(String(move.after.role.dropFirst(2))) · \(name) (번호 #\(move.before.id)→#\(move.after.id))")
        }
        for item in removed {
            lines.append("- \(MacPresence.describeOne(item))")
        }
        for group in ambiguousGroups {
            let roleName = String(group.role.dropFirst(2))
            let safeTitle = MacPresence.safeElementTitle(group.title)
            let members = group.current.map(MacPresence.describeOne).joined(separator: ", ")
            let suffix = members.isEmpty ? "없음" : members
            lines.append("~ 중복 그룹 \(roleName) · \(safeTitle) (\(group.previousCount)→\(group.current.count)): \(suffix)")
        }
        if lines.count > limit {
            let extra = lines.count - limit
            lines = Array(lines.prefix(limit)) + ["… 외 \(extra)건"]
        }
        return lines.joined(separator: "\n")
    }
}

extension MacPresence {
    public static let editableFieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    public static func isEditableField(_ role: String) -> Bool {
        editableFieldRoles.contains(role)
    }

    public static func isSecureField(_ element: UIElementInfo) -> Bool {
        element.role == "AXSecureTextField"
    }

    public static func safeElementTitle(_ raw: String) -> String {
        guard !raw.isEmpty else { return "(이름 없음)" }
        if SecretText.Strict.trips(raw) { return SecretText.Strict.hiddenLine }
        let scrubbed = SecretText.scrub(raw)
        return scrubbed.count > 120 ? String(scrubbed.prefix(120)) + "…" : scrubbed
    }

    public static func safeElementTitle(_ element: UIElementInfo) -> String {
        guard !element.title.isEmpty else { return "(이름 없음)" }
        if element.allTexts.contains(where: SecretText.Strict.trips)
            || SecretText.Strict.trips(element.allTexts.joined(separator: "\n")) {
            return SecretText.Strict.hiddenLine
        }
        return safeElementTitle(element.title)
    }

    public static func describeOne(_ element: UIElementInfo) -> String {
        let name = safeElementTitle(element)
        return "[#\(element.id)] \(String(element.role.dropFirst(2))) · \(name)\(element.enabled ? "" : " · 꺼짐")"
    }

    public static func matchElement(_ elements: [UIElementInfo], role: String?, title: String?, index: Int?) -> UIElementInfo? {
        let roleWanted = role.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : axRole($0) }
        if let index {
            guard let found = elements.first(where: { $0.id == index && isPressable($0.role) }) else { return nil }
            if let roleWanted, found.role != roleWanted { return nil }
            if let title = title?.trimmingCharacters(in: .whitespaces), !title.isEmpty,
               !found.title.lowercased().contains(title.lowercased()) {
                return nil
            }
            return found
        }
        guard let title, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return match(elements, role: role, title: title)
    }

    public enum FieldMatch: Sendable, Equatable {
        case matched(UIElementInfo)
        case secure(UIElementInfo)
        case notFound
    }

    public static func matchField(_ elements: [UIElementInfo], role: String?, title: String?, index: Int?) -> FieldMatch {
        let roleWanted = role.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : axRole($0) }
        if let index {
            guard let found = elements.first(where: { $0.id == index && fieldRoles.contains($0.role) }) else { return .notFound }
            if isSecureField(found) { return .secure(found) }
            if let roleWanted, found.role != roleWanted { return .notFound }
            if let title = title?.trimmingCharacters(in: .whitespaces), !title.isEmpty,
               !found.title.lowercased().contains(title.lowercased()) {
                return .notFound
            }
            return .matched(found)
        }
        let wanted = title?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let candidates = elements.filter { fieldRoles.contains($0.role) && (roleWanted == nil || $0.role == roleWanted) }
        if wanted.isEmpty {
            if candidates.count == 1 {
                return isSecureField(candidates[0]) ? .secure(candidates[0]) : .matched(candidates[0])
            }
            return .notFound
        }
        let exact = candidates.filter { $0.title.lowercased() == wanted }
        let partial = candidates.filter { $0.title.lowercased().contains(wanted) }
        for group in [exact, partial] {
            if let secure = group.first(where: isSecureField) { return .secure(secure) }
            if let enabled = group.first(where: \.enabled) { return .matched(enabled) }
            if let first = group.first { return .matched(first) }
        }
        return .notFound
    }

    public static func editableFieldHints(_ elements: [UIElementInfo]) -> [String] {
        elements.filter { isEditableField($0.role) && $0.enabled }.prefix(missingLimit).map {
            "[#\($0.id)] \(safeElementTitle($0))"
        }
    }

    public static func diff(previous: [UIElementInfo], current: [UIElementInfo]) -> AXTreeDiff {
        struct Bucket: Hashable {
            let role: String
            let title: String
        }
        var prevBuckets: [Bucket: [UIElementInfo]] = [:]
        var currBuckets: [Bucket: [UIElementInfo]] = [:]
        var orderedBuckets: [Bucket] = []
        var seenBuckets: Set<Bucket> = []

        for item in current {
            let b = Bucket(role: item.role, title: item.title)
            currBuckets[b, default: []].append(item)
            if seenBuckets.insert(b).inserted { orderedBuckets.append(b) }
        }
        for item in previous {
            let b = Bucket(role: item.role, title: item.title)
            prevBuckets[b, default: []].append(item)
            if seenBuckets.insert(b).inserted { orderedBuckets.append(b) }
        }

        var added: [UIElementInfo] = []
        var removed: [UIElementInfo] = []
        var changed: [AXTreeDiff.Change] = []
        var reindexed: [AXTreeDiff.Change] = []
        var ambiguousGroups: [AXTreeDiff.AmbiguousGroup] = []

        func hasUniqueIDs(_ items: [UIElementInfo]) -> Bool {
            var seen: Set<String> = []
            for item in items {
                guard let id = item.axIdentifier, !id.isEmpty, seen.insert(id).inserted else { return false }
            }
            return true
        }

        for bucket in orderedBuckets {
            let prev = prevBuckets[bucket] ?? []
            let curr = currBuckets[bucket] ?? []
            if prev.count <= 1 && curr.count <= 1 {
                switch (prev.first, curr.first) {
                case (nil, let c?): added.append(c)
                case (let p?, nil): removed.append(p)
                case (let p?, let c?):
                    if p.enabled != c.enabled {
                        changed.append(.init(before: p, after: c))
                    } else if p.id != c.id {
                        reindexed.append(.init(before: p, after: c))
                    }
                case (nil, nil): break
                }
            } else if hasUniqueIDs(prev) && hasUniqueIDs(curr) {
                let prevByID = Dictionary(uniqueKeysWithValues: prev.map { ($0.axIdentifier!, $0) })
                let currByID = Dictionary(uniqueKeysWithValues: curr.map { ($0.axIdentifier!, $0) })
                for item in curr {
                    if let old = prevByID[item.axIdentifier!] {
                        if old.enabled != item.enabled {
                            changed.append(.init(before: old, after: item))
                        } else if old.id != item.id {
                            reindexed.append(.init(before: old, after: item))
                        }
                    } else {
                        added.append(item)
                    }
                }
                for item in prev where currByID[item.axIdentifier!] == nil {
                    removed.append(item)
                }
            } else {
                let sameShape = prev.count == curr.count
                    && zip(prev, curr).allSatisfy {
                        $0.enabled == $1.enabled && $0.id == $1.id
                            && $0.axIdentifier == $1.axIdentifier && $0.texts == $1.texts
                    }
                if !sameShape {
                    ambiguousGroups.append(.init(role: bucket.role, title: bucket.title, previousCount: prev.count, current: curr))
                }
            }
        }
        return AXTreeDiff(added: added, removed: removed, changed: changed, reindexed: reindexed, ambiguousGroups: ambiguousGroups)
    }

    public static func matchesWait(_ window: AppWindowElements, text: String?, title: String?, role: String?, enabled: Bool?) -> Bool {
        let wantedText = text?.trimmingCharacters(in: .whitespaces).lowercased()
        let wantedTitle = title?.trimmingCharacters(in: .whitespaces).lowercased()
        let roleWanted = role.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : axRole($0) }

        if (wantedTitle != nil && !wantedTitle!.isEmpty) || roleWanted != nil || enabled != nil {
            let matched = window.elements.contains { element in
                if let roleWanted, element.role != roleWanted { return false }
                if let wantedTitle, !wantedTitle.isEmpty,
                   !element.allTexts.contains(where: { $0.lowercased().contains(wantedTitle) }) {
                    return false
                }
                if let enabled, element.enabled != enabled { return false }
                return true
            }
            guard matched else { return false }
        }

        if let wantedText, !wantedText.isEmpty {
            let pool = (window.windowTexts ?? []) + window.elements.flatMap(\.allTexts)
            guard pool.contains(where: { $0.lowercased().contains(wantedText) }) else { return false }
        }

        return true
    }
}
