import Foundation
import Darwin
import DarvisCore

package final class ACPReadOnlyCopy: @unchecked Sendable {
    package static let entryLimit = 400_000

    package struct Entry: Equatable, Sendable {
        let inode: UInt64, size: Int64, mode: UInt16
        let modified: Int, modifiedNanos: Int, changed: Int, changedNanos: Int
        let link: String?
    }

    package let holder: URL
    package let work: URL
    private let baseline: [String: Entry]

    private init(holder: URL, work: URL, baseline: [String: Entry]) {
        self.holder = holder; self.work = work; self.baseline = baseline
    }

    package static let copyFailed = "읽기 전용 복사본 만들기 실패 · 같은 디스크의 임시 폴더 필요" // copy:prompt
    package static let tooBig = "폴더가 너무 커서 읽기 전용 실행 안 함 · 파일 \(entryLimit)개 이하" // copy:prompt

    package static func make(project: URL) throws -> ACPReadOnlyCopy {
        let manager = FileManager.default
        guard let holder = try? manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: project, create: true) else {
            throw DarvisError.unsupported(copyFailed)
        }
        let name = project.lastPathComponent.isEmpty ? "project" : project.lastPathComponent
        let work = holder.appendingPathComponent(name, isDirectory: true)
        var cloned = clonefile(project.path, work.path, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0
        if !cloned {
            try? manager.removeItem(at: work)
            cloned = (try? manager.copyItem(at: project, to: work)) != nil
        }
        guard cloned, let baseline = fingerprint(work) else {
            try? manager.removeItem(at: holder)
            throw DarvisError.unsupported(cloned ? tooBig : copyFailed)
        }
        return ACPReadOnlyCopy(holder: holder, work: work, baseline: baseline)
    }

    package static func fingerprint(_ root: URL) -> [String: Entry]? {
        var result: [String: Entry] = [:]
        guard let top = entry(root.path) else { return nil }
        result["."] = top
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return nil }
        while let relative = walker.nextObject() as? String {
            guard result.count <= entryLimit else { return nil }
            guard let found = entry(root.appendingPathComponent(relative).path) else { continue }
            result[relative] = found
        }
        return result
    }

    private static func entry(_ path: String) -> Entry? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var link: String?
        if (info.st_mode & S_IFMT) == S_IFLNK { link = try? FileManager.default.destinationOfSymbolicLink(atPath: path) }
        return Entry(inode: UInt64(info.st_ino), size: Int64(info.st_size), mode: UInt16(info.st_mode),
                     modified: info.st_mtimespec.tv_sec, modifiedNanos: info.st_mtimespec.tv_nsec,
                     changed: info.st_ctimespec.tv_sec, changedNanos: info.st_ctimespec.tv_nsec, link: link)
    }

    package func changes() -> [String] {
        guard let now = Self.fingerprint(work) else { return ["."] }
        var changed = Set<String>()
        for (path, entry) in now where baseline[path] != entry { changed.insert(path) }
        for path in baseline.keys where now[path] == nil { changed.insert(path) }
        return changed.filter { !Self.gitBookkeeping($0) }.sorted()
    }

    static func gitBookkeeping(_ path: String) -> Bool { path == ".git" || path.hasPrefix(".git/") }

    @discardableResult
    package func remove() -> String? {
        do { try FileManager.default.removeItem(at: holder) }
        catch { return FileManager.default.fileExists(atPath: holder.path) ? error.localizedDescription : nil }
        return nil
    }

    package static func changedLine(worker: String, paths: [String]) -> String {
        let shown = paths.filter { $0 != "." }.prefix(5).map { SecretText.scrub(String($0.prefix(200))) }
        let list = shown.isEmpty ? "" : " · " + shown.joined(separator: ", ") + (paths.count > shown.count ? " 외 \(paths.count - shown.count)곳" : "")
        return "읽기 전용 실패 · \(worker)이(가) 묻지 않고 파일을 바꿈\(list) · 원래 폴더는 그대로, 복사본은 버림" // copy:prompt
    }
}

package enum ACPSandbox {
    package static let launcher = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    package static let missing = "읽기 전용 실행 실패 · macOS 샌드박스(sandbox-exec) 없음" // copy:prompt

    package static func protectedFolders(project: URL) -> [String] {
        var folders: [String] = []
        func add(_ path: String) {
            guard let real = realPath(path), !folders.contains(real) else { return }
            folders.append(real)
        }
        add(project.path)
        var current = URL(fileURLWithPath: realPath(project.path) ?? project.path)
        for _ in 0..<64 {
            let dotGit = current.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isFolder) {
                add(current.path)
                if !isFolder.boolValue, let text = try? String(contentsOf: dotGit, encoding: .utf8),
                   let line = text.split(separator: "\n").first, line.hasPrefix("gitdir:") {
                    let raw = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                    let gitDir = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : current.appendingPathComponent(raw)
                    add(gitDir.path)
                    if let common = try? String(contentsOf: gitDir.appendingPathComponent("commondir"), encoding: .utf8) {
                        let value = common.trimmingCharacters(in: .whitespacesAndNewlines)
                        add(value.hasPrefix("/") ? value : gitDir.appendingPathComponent(value).path)
                    }
                }
                break
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return folders
    }

    package static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    package static func profile(denying folders: [String]) -> String {
        let rules = folders.map { "(deny file-write* (subpath \"\(quoted($0))\"))" }.joined(separator: "\n")
        return "(version 1)\n(allow default)\n" + rules + "\n"
    }

    private static func quoted(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    package static func wrap(executable: URL, arguments: [String], denying folders: [String]) -> (executable: URL, arguments: [String])? {
        guard !folders.isEmpty, FileManager.default.isExecutableFile(atPath: launcher.path) else { return nil }
        return (launcher, ["-p", profile(denying: folders), executable.path] + arguments)
    }
}
