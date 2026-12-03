import Foundation

public struct TaskOutput: Codable, Sendable, Equatable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case image, video, file, pr }
    public var kind: Kind
    public var location: String
    public var name: String
    public init(kind: Kind, location: String, name: String) { self.kind = kind; self.location = location; self.name = name }
    public var id: String { location }
    public var hasPicture: Bool { kind == .image || kind == .video }
    public var kindWord: String {
        switch kind {
        case .image: "그림"
        case .video: "영상"
        case .file: "파일"
        case .pr: "PR"
        }
    }
}

public enum TaskOutputs {
    public static let limit = 12
    public static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp"]
    public static let videoTypes: Set<String> = ["mov", "mp4", "m4v"]

    public static func kind(of path: String) -> TaskOutput.Kind {
        let type = (path as NSString).pathExtension.lowercased()
        return imageTypes.contains(type) ? .image : videoTypes.contains(type) ? .video : .file
    }

    public static func files(_ changed: [String], root: URL) -> [TaskOutput] {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        var media: [TaskOutput] = [], others: [TaskOutput] = []
        for relative in changed where !relative.isEmpty && !relative.hasPrefix("/") {
            guard media.count < limit else { break }
            let file = URL(fileURLWithPath: base).appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
            guard file.path.hasPrefix(base + "/"),
                  (try? FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType) == .typeRegular else { continue }
            let output = TaskOutput(kind: kind(of: file.path), location: file.path, name: file.lastPathComponent)
            if output.hasPicture { media.append(output) } else if others.count < limit { others.append(output) }
        }
        return Array((media + others).prefix(limit))
    }

    public static func prs(in text: String) -> [TaskOutput] {
        TaskPRFollow.openedLinks(in: text).map {
            TaskOutput(kind: .pr, location: "https://github.com/\($0.repo)/pull/\($0.number)", name: "PR #\($0.number)")
        }
    }

    public static func merged(files: [TaskOutput], prs: [TaskOutput]) -> [TaskOutput] {
        var seen = Set<String>()
        let ordered = files.filter(\.hasPicture) + prs + files.filter { !$0.hasPicture }
        return Array(ordered.filter { seen.insert($0.location).inserted }.prefix(limit))
    }

    public static func split(_ outputs: [TaskOutput], shown: Int) -> (pictures: [TaskOutput], chips: [TaskOutput], more: Int) {
        let all = outputs.filter(\.hasPicture)
        let pictures = Array(all.prefix(shown))
        let chips = Array(all.dropFirst(shown)) + outputs.filter { !$0.hasPicture }
        return (pictures, chips, outputs.count - pictures.count - chips.count)
    }

    public static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func fits(_ outputs: [TaskOutput]) -> Bool {
        outputs.count <= limit && outputs.allSatisfy { output in
            output.name.utf8.count <= 1_024 && output.location.utf8.count <= WorkReceipt.pathBytes * 2
                && (output.kind == .pr ? output.location.hasPrefix("https://github.com/") : output.location.hasPrefix("/"))
        }
    }
}

extension TaskStore {
    @discardableResult
    public func setOutputs(_ id: UUID, _ outputs: [TaskOutput]) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].status.isTerminal, records[index].outputs == nil, !outputs.isEmpty else { return false }
        guard TaskOutputs.fits(outputs) else { throw DarvisError.invalidRequest }
        var next = records
        next[index].outputs = outputs
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }
}
