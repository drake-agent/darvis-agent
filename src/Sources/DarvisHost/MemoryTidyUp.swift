import Foundation
import Darwin
import DarvisCore

public enum MemoryTidyUp {
    public static let targetIndexLines = 40
    public static let maxIndexLines = 80
    public static let maxFiledLines = 20
    public static let maxTopicSlugLength = 64
    public static let maxFileBytes = 1_048_576
    public static let topicsFolderName = "memory"
    public static let undoFileName = ".memory.md.undo"

    public struct TopicUpdate: Codable, Equatable, Sendable {
        public var slug: String
        public var heading: String
        public var lines: [String]
        public init(slug: String, heading: String, lines: [String]) {
            self.slug = slug; self.heading = heading; self.lines = lines
        }
    }

    public struct Proposal: Codable, Equatable, Sendable {
        public var indexLines: [String]
        public var topics: [TopicUpdate]
        public var replaced: [String]
        public init(indexLines: [String], topics: [TopicUpdate] = [], replaced: [String] = []) {
            self.indexLines = indexLines; self.topics = topics; self.replaced = replaced
        }
    }

    public struct ApplyResult: Equatable, Sendable {
        public var indexLineCount: Int
        public var filedTopicSlugs: [String]
        public var hadUndoSnapshot: Bool
        public init(indexLineCount: Int, filedTopicSlugs: [String], hadUndoSnapshot: Bool) {
            self.indexLineCount = indexLineCount
            self.filedTopicSlugs = filedTopicSlugs
            self.hadUndoSnapshot = hadUndoSnapshot
        }
    }

    public enum TidyError: Swift.Error, Equatable, LocalizedError {
        case emptyIndex
        case tooManyIndexLines(Int)
        case tooManyFiledLines(Int)
        case invalidTopicSlug(String)
        case emptyTopic(String)
        case secretDetected
        case symlinkRefused
        case fileTooLarge(String)
        case noUndoSnapshot
        case ioFailed(String)

        public var errorDescription: String? {
            switch self {
            case .emptyIndex: return "memory.md 인덱스 줄이 비어 있어요."
            case .tooManyIndexLines(let count): return "memory.md 인덱스가 너무 길어요 (\(count)줄)."
            case .tooManyFiledLines(let count): return "한 번에 옮길 수 있는 기억 줄 수를 넘었어요 (\(count)줄)."
            case .invalidTopicSlug(let slug): return "토픽 파일 이름이 올바르지 않아요: \(slug)"
            case .emptyTopic(let slug): return "토픽 내용이 비어 있어요: \(slug)"
            case .secretDetected: return "비밀번호나 키처럼 보이는 내용이 있어 기억을 정리하지 않았어요."
            case .symlinkRefused: return "심볼릭 링크 경로는 정리할 수 없어요."
            case .fileTooLarge(let name): return "파일이 너무 커서 정리할 수 없어요: \(name)"
            case .noUndoSnapshot: return "되돌릴 memory.md 스냅샷이 없어요."
            case .ioFailed(let detail): return "memory.md 정리 저장 실패: \(detail)"
            }
        }
    }

    public static func isValidTopicSlug(_ slug: String) -> Bool {
        guard !slug.isEmpty, slug.count <= maxTopicSlugLength else { return false }
        return slug.wholeMatch(of: #/[a-z0-9]+(?:-[a-z0-9]+)*/#) != nil
    }

    public static func buildPrompt(currentMemory: String, today: String) -> String {
        """
        Compact Darvis's personal memory.md into a JSON object matching:
        {"indexLines":["- ..."],"topics":[{"slug":"topic-name","heading":"Topic Title","lines":["- ..."]}],"replaced":["..."]}
        Rules:
        - Keep indexLines short (target ~\(targetIndexLines) lines, max \(maxIndexLines)), one line per enduring personal fact.
        - Move verbose details into topics (at most \(maxFiledLines) filed lines total per run) and leave one pointer line in indexLines like "- \(today) <summary>: memory/<slug>.md".
        - Topic slugs must be lowercase ASCII words joined by hyphens (a-z, 0-9, -).
        - Never include secrets, API keys, tokens, passwords, or Dasks board protocol rules.
        - Return valid JSON only with no markdown fence.

        Current memory.md:
        \(SecretText.scrub(currentMemory))
        """
    }

    public static func validate(_ proposal: Proposal) throws -> Proposal {
        var cleanedIndex: [String] = []
        for raw in proposal.indexLines {
            let line = cleanLine(raw)
            guard !line.isEmpty else { continue }
            guard !SecretText.Strict.trips(raw), !SecretText.Strict.trips(line) else { throw TidyError.secretDetected }
            cleanedIndex.append(line)
        }
        guard !cleanedIndex.isEmpty else { throw TidyError.emptyIndex }
        guard cleanedIndex.count <= maxIndexLines else { throw TidyError.tooManyIndexLines(cleanedIndex.count) }

        var cleanedTopics: [TopicUpdate] = []
        var totalFiled = 0
        var seenSlugs: Set<String> = []
        for topic in proposal.topics {
            guard isValidTopicSlug(topic.slug), seenSlugs.insert(topic.slug).inserted else {
                throw TidyError.invalidTopicSlug(topic.slug)
            }
            let heading = cleanLine(topic.heading)
            guard !heading.isEmpty else { throw TidyError.emptyTopic(topic.slug) }
            guard !SecretText.Strict.trips(topic.heading), !SecretText.Strict.trips(heading) else { throw TidyError.secretDetected }

            var topicLines: [String] = []
            for raw in topic.lines {
                let line = cleanLine(raw)
                guard !line.isEmpty else { continue }
                guard !SecretText.Strict.trips(raw), !SecretText.Strict.trips(line) else { throw TidyError.secretDetected }
                topicLines.append(line)
            }
            guard !topicLines.isEmpty else { throw TidyError.emptyTopic(topic.slug) }
            totalFiled += topicLines.count
            guard totalFiled <= maxFiledLines else { throw TidyError.tooManyFiledLines(totalFiled) }
            cleanedTopics.append(TopicUpdate(slug: topic.slug, heading: heading, lines: topicLines))
        }

        let cleanedReplaced = proposal.replaced.map(cleanLine).filter { !$0.isEmpty }
        return Proposal(indexLines: cleanedIndex, topics: cleanedTopics, replaced: cleanedReplaced)
    }

    @discardableResult
    public static func apply(_ proposal: Proposal, in folder: URL = DarvisSoul.folder) throws -> ApplyResult {
        let valid = try validate(proposal)
        try ensureRealDirectory(folder)

        let memoryURL = folder.appendingPathComponent(DarvisSoul.memory.fileName)
        let undoURL = folder.appendingPathComponent(undoFileName)
        let priorData = try readRegularBytesIfPresent(memoryURL) ?? Data(DarvisSoul.memory.defaultText.utf8)
        _ = try readRegularBytesIfPresent(undoURL)

        let topicsDir = folder.appendingPathComponent(topicsFolderName, isDirectory: true)
        var topicsDirExisted = false
        var preparedTopics: [(slug: String, url: URL, prior: Data?, next: Data)] = []
        if !valid.topics.isEmpty {
            var dirInfo = stat()
            if lstat(topicsDir.path, &dirInfo) == 0 {
                if (dirInfo.st_mode & S_IFMT) == S_IFLNK { throw TidyError.symlinkRefused }
                guard (dirInfo.st_mode & S_IFMT) == S_IFDIR else {
                    throw TidyError.ioFailed("memory 경로가 폴더가 아니에요.")
                }
                topicsDirExisted = true
            } else if errno != ENOENT {
                throw TidyError.ioFailed("memory 폴더를 확인할 수 없어요.")
            }
            for topic in valid.topics {
                let topicURL = topicsDir.appendingPathComponent("\(topic.slug).md")
                let existingData = topicsDirExisted ? try readRegularBytesIfPresent(topicURL) : nil
                let existingText = existingData.map { String(decoding: $0, as: UTF8.self) }
                let updated = mergeTopic(existing: existingText, heading: topic.heading, newLines: topic.lines)
                let nextData = Data(updated.utf8)
                guard nextData.count <= maxFileBytes else { throw TidyError.fileTooLarge(topicURL.lastPathComponent) }
                preparedTopics.append((slug: topic.slug, url: topicURL, prior: existingData, next: nextData))
            }
        }

        let header = "# Darvis 개인 기억 (memory.md)\n\n"
        let renderedData = Data((header + valid.indexLines.joined(separator: "\n") + "\n").utf8)
        guard renderedData.count <= maxFileBytes else { throw TidyError.fileTooLarge(memoryURL.lastPathComponent) }

        var createdTopicsDir = false
        var stagedFiles: [(temp: URL, target: URL)] = []
        var committed: [(temp: URL, target: URL, swap: AgentInboxFiles.Swap)] = []

        func cleanupStaged(preserving preserved: Set<URL> = []) {
            for entry in stagedFiles where !preserved.contains(entry.temp) {
                _ = unlink(entry.temp.path)
            }
            if createdTopicsDir {
                _ = rmdir(topicsDir.path)
            }
        }

        func rollbackCommitted() -> [String] {
            var errors: [String] = []
            var preserved: Set<URL> = []
            for entry in committed.reversed() {
                switch entry.swap {
                case .swapped:
                    do {
                        let res = try AgentInboxFiles.swap(entry.temp, into: entry.target)
                        if res == .collided {
                            preserved.insert(entry.temp)
                            errors.append("\(entry.target.lastPathComponent): 동시 변경으로 복원 충돌 (원본 보존: \(entry.temp.lastPathComponent))")
                        }
                    } catch {
                        preserved.insert(entry.temp)
                        errors.append("\(entry.target.lastPathComponent): \(error.localizedDescription) (원본 보존: \(entry.temp.lastPathComponent))")
                    }
                case .created:
                    _ = unlink(entry.target.path)
                case .collided:
                    break
                }
            }
            cleanupStaged(preserving: preserved)
            return errors
        }

        do {
            if !preparedTopics.isEmpty {
                if !topicsDirExisted {
                    try FileManager.default.createDirectory(at: topicsDir, withIntermediateDirectories: false,
                                                            attributes: [.posixPermissions: 0o700])
                    createdTopicsDir = true
                }
                try ensureRealDirectory(topicsDir)
                for topic in preparedTopics {
                    try refuseSymlinkIfPresent(topic.url)
                    let tmp = try AgentInboxFiles.writeTemporary(topic.next, beside: topic.url, mode: 0o600)
                    stagedFiles.append((temp: tmp, target: topic.url))
                }
            }
            try refuseSymlinkIfPresent(undoURL)
            let undoTmp = try AgentInboxFiles.writeTemporary(priorData, beside: undoURL, mode: 0o600)
            stagedFiles.append((temp: undoTmp, target: undoURL))

            try refuseSymlinkIfPresent(memoryURL)
            let memoryTmp = try AgentInboxFiles.writeTemporary(renderedData, beside: memoryURL, mode: 0o600)
            stagedFiles.append((temp: memoryTmp, target: memoryURL))
        } catch let tidyError as TidyError {
            cleanupStaged()
            throw tidyError
        } catch {
            cleanupStaged()
            throw TidyError.ioFailed(error.localizedDescription)
        }

        do {
            for entry in stagedFiles {
                try refuseSymlinkIfPresent(entry.target)
                let swapResult = try AgentInboxFiles.swap(entry.temp, into: entry.target)
                if swapResult == .collided {
                    throw TidyError.ioFailed("파일이 동시에 변경됐어요: \(entry.target.lastPathComponent)")
                }
                committed.append((temp: entry.temp, target: entry.target, swap: swapResult))
            }
        } catch let tidyError as TidyError {
            let rollbackErrors = rollbackCommitted()
            if !rollbackErrors.isEmpty {
                throw TidyError.ioFailed("\(tidyError.localizedDescription) (롤백 오류: \(rollbackErrors.joined(separator: "; ")))")
            }
            throw tidyError
        } catch {
            let rollbackErrors = rollbackCommitted()
            let suffix = rollbackErrors.isEmpty ? "" : " (롤백 오류: \(rollbackErrors.joined(separator: "; ")))"
            throw TidyError.ioFailed(error.localizedDescription + suffix)
        }

        for entry in committed where entry.swap == .swapped {
            _ = unlink(entry.temp.path)
        }

        return ApplyResult(indexLineCount: valid.indexLines.count,
                           filedTopicSlugs: preparedTopics.map(\.slug),
                           hadUndoSnapshot: true)
    }

    public static func undo(in folder: URL = DarvisSoul.folder) throws {
        try ensureRealDirectory(folder)
        let memoryURL = folder.appendingPathComponent(DarvisSoul.memory.fileName)
        let undoURL = folder.appendingPathComponent(undoFileName)
        try refuseSymlinkIfPresent(memoryURL)
        guard let prior = try readRegularBytesIfPresent(undoURL) else { throw TidyError.noUndoSnapshot }
        do {
            try ProtectedFile.replace(memoryURL, with: prior, protectionClass: ProtectedFile.untilFirstUnlock)
            try? FileManager.default.removeItem(at: undoURL)
        } catch {
            throw TidyError.ioFailed(error.localizedDescription)
        }
    }

    public static func canUndo(in folder: URL = DarvisSoul.folder) -> Bool {
        let undoURL = folder.appendingPathComponent(undoFileName)
        var info = stat()
        return lstat(undoURL.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func cleanLine(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        var before = ""
        while before != text {
            before = text
            for tag in DarvisSoul.tags { text = text.replacingOccurrences(of: tag, with: "", options: .caseInsensitive) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mergeTopic(existing: String?, heading: String, newLines: [String]) -> String {
        if let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let currentLines = existing.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            let additions = newLines.filter { !currentLines.contains($0) }
            guard !additions.isEmpty else { return existing.hasSuffix("\n") ? existing : existing + "\n" }
            let base = existing.hasSuffix("\n") ? existing : existing + "\n"
            return base + additions.joined(separator: "\n") + "\n"
        }
        return "# \(heading)\n\n" + newLines.joined(separator: "\n") + "\n"
    }

    private static func ensureRealDirectory(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw TidyError.ioFailed("폴더가 없어요: \(url.lastPathComponent)") }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw TidyError.symlinkRefused }
    }

    private static func refuseSymlinkIfPresent(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            if (info.st_mode & S_IFMT) == S_IFLNK { throw TidyError.symlinkRefused }
        }
    }

    private static func readRegularBytesIfPresent(_ url: URL, maxBytes: Int = maxFileBytes) throws -> Data? {
        var preInfo = stat()
        if lstat(url.path, &preInfo) != 0 {
            if errno == ENOENT { return nil }
            throw TidyError.ioFailed("파일 정보를 읽지 못했어요: \(url.lastPathComponent)")
        }
        let kind = preInfo.st_mode & S_IFMT
        if kind == S_IFLNK { throw TidyError.symlinkRefused }
        guard kind == S_IFREG else { throw TidyError.ioFailed("일반 파일이 아니에요: \(url.lastPathComponent)") }

        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 {
            if errno == ELOOP { throw TidyError.symlinkRefused }
            if errno == ENOENT { return nil }
            throw TidyError.ioFailed("파일을 열지 못했어요: \(url.lastPathComponent)")
        }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw TidyError.ioFailed("파일 상태를 읽지 못했어요: \(url.lastPathComponent)")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw TidyError.ioFailed("일반 파일이 아니에요: \(url.lastPathComponent)")
        }
        if info.st_size > maxBytes { throw TidyError.fileTooLarge(url.lastPathComponent) }

        var data = Data()
        data.reserveCapacity(max(0, Int(info.st_size)))
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                if data.count + count > maxBytes { throw TidyError.fileTooLarge(url.lastPathComponent) }
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR || errno == EAGAIN {
                continue
            } else {
                throw TidyError.ioFailed("파일을 읽지 못했어요: \(url.lastPathComponent)")
            }
        }
        return data
    }
}
