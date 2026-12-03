import Foundation
import DarvisCore

public typealias CompareWriter = @Sendable (_ system: String, _ input: String, _ engine: ModelPreferences.Conversation?) async throws -> String

extension HostClient: CompareHost {
    public func setCompareWriter(_ writer: CompareWriter?) { compareWriter = writer }

    public func compareRefusal(_ request: CompareRequest, openCards: Bool) async -> String? {
        guard (CompareRun.minAgents...CompareRun.maxAgents).contains(request.entries.count), request.bots.count == request.entries.count,
              Set(request.labels).count == request.entries.count else {
            return request.names.isEmpty ? "비교 기본 묶음에 봇이 2~3개 있어야 해요. 비교할 봇이나 에이전트를 2~3개 말해 주세요." // copy:prompt
                : "비교할 봇이나 에이전트는 서로 다른 2~3개여야 해요. 이름을 말하지 않으면 비교 기본 묶음 2~3개를 써요." // copy:prompt
        }
        if request.mode == .build, let index = request.access.firstIndex(of: .readOnly), request.labels.indices.contains(index) {
            return "\(request.labels[index])는 읽기 전용 봇이라 만들기 비교에 쓰지 않아요. 계획이나 리뷰로 비교하세요." // copy:prompt
        }
        for (index, entry) in request.entries.enumerated() {
            if let reason = await dispatchRefusal(entry, openCards: openCards) { return "\(request.labels[index]): \(reason)" }
        }
        let records = await store.all()
        let active = records.filter { $0.dispatchedBy != nil && [.queued, .running, .awaitingInput, .awaitingApproval].contains($0.status) }.count
        let waiting = openCards ? records.filter { [ConversationToolCatalog.dispatchCoding, ConversationToolCatalog.compareAgents]
            .contains($0.pendingApproval?.irreversible ?? "") }.count : 0
        guard active + waiting + dispatchReserved.count + request.entries.count <= CodingDispatcher.cap else {
            return "맡긴 코딩 작업이 \(CodingDispatcher.cap)개까지라 비교 실행 \(request.entries.count)개를 더 시작할 수 없어요. 하나가 끝난 뒤 다시 부르세요." // copy:prompt
        }
        if request.mode == .build, !(await AgentWorkspace.repositoryTop(URL(fileURLWithPath: request.folder))) {
            return "만들기 비교는 커밋이 있는 git 저장소의 맨 위 폴더에서만 돼요. 계획이나 리뷰로 비교하거나 폴더를 확인하세요." // copy:prompt
        }
        return nil
    }

    public func submitCompare(_ request: CompareRequest, approval: UUID, turn: UUID) async throws -> (group: UUID, tasks: [TaskRecord]) {
        let ids = CompareRequest.ids(approval: approval, count: request.entries.count)
        let existing = await store.all().filter { $0.compare?.group == ids.group }
        if !existing.isEmpty { return (ids.group, existing.sorted { ($0.compare?.slot ?? 0) < ($1.compare?.slot ?? 0) }) }
        if let reason = await compareRefusal(request, openCards: false) { throw DarvisError.unsupported(reason) }
        dispatchReserved.formUnion(ids.requests)
        defer { dispatchReserved.subtract(ids.requests) }
        var made: [TaskRecord] = []
        for (slot, entry) in request.entries.enumerated() {
            var task = entry.request(id: ids.requests[slot], turn: turn)
            task.compare = CompareMark(group: ids.group, slot: slot, size: request.entries.count, question: request.question, bot: request.bots[slot])
            made.append(acknowledged(try await accept(task)))
            dispatchReserved.remove(ids.requests[slot])
        }
        return (ids.group, made)
    }

    public func checkCompare(now: Date = Date()) async {
        guard await store.comparePending() else { return }
        for run in CompareRun.ready(await store.all()) {
            var synthesis = run.fallbackSynthesis, recommended: Int?
            let engine = ConversationChainLedger.shared.engine(answered: run.turn)
            if let writer = compareWriter, !SecretText.containsCredentials(run.writerInput),
               let output = try? await writer(CompareRun.writerSystem, run.writerInput, engine),
               let verdict = run.verdict(output) {
                synthesis = run.synthesis(verdict); recommended = verdict.pick
            }
            let noteID = UUID()
            do {
                guard let write = try await store.summarizeCompare(group: run.id, tasks: run.entries.map(\.taskID), synthesis: synthesis,
                                                                   recommended: recommended, line: run.contextLine(synthesis),
                                                                   noteID: noteID, now: now) else { continue }
                if let chain = write.chain { ConversationChainLedger.shared.answeredOutsideSessions(chain: chain, turnID: noteID) }
                notifyChanged()
            } catch { continue }
        }
    }

    public func compareShown(_ group: UUID) async {
        if (try? await store.markCompareShown(group: group)) == true { notifyChanged() }
    }

    public func comparePickLine(group: UUID, slot: Int) async -> Result<String, CompareRefusal> {
        guard let run = CompareRun.group(group, in: await store.all()) else { return .failure(.init("그 비교 실행을 찾지 못했어요.")) } // copy:prompt
        guard run.synthesis != nil else { return .failure(.init("비교 실행이 아직 끝나지 않았어요.")) } // copy:prompt
        guard let kept = run.entry(slot: slot) else { return .failure(.init("그 비교 실행에는 \(CompareRun.letter(slot))가 없어요.")) } // copy:prompt
        let removed = Self.removable(run, keeping: slot).map(\.label)
        if let picked = run.picked {
            guard picked == slot, !removed.isEmpty else { return .failure(.init("이미 \(CompareRun.letter(picked))를 골랐어요.")) } // copy:prompt
            return .success("비교 결과 정리하기: \(kept.label) 남기기 · \(removed.joined(separator: ", ")) 작업 공간 지우기") // copy:prompt
        }
        return .success("비교 결과 고르기: \(kept.label) 남기기" + (removed.isEmpty ? "" : " · \(removed.joined(separator: ", ")) 작업 공간 지우기")) // copy:prompt
    }

    public func pickCompare(group: UUID, slot: Int) async throws -> String {
        guard case .success = await comparePickLine(group: group, slot: slot), let run = CompareRun.group(group, in: await store.all()),
              let kept = run.entry(slot: slot) else { throw DarvisError.unsupported("지금은 고를 수 없어요. 비교 실행을 다시 확인하세요.") } // copy:prompt
        guard try await store.pickCompare(group: group, slot: slot) else {
            throw DarvisError.unsupported("이미 다른 결과를 골랐거나 아직 끝나지 않은 비교 실행이에요.") // copy:prompt
        }
        var discarded: Set<UUID> = [], failed: [String] = []
        for entry in Self.removable(run, keeping: slot) {
            guard case .worktree(let path, let branch, _) = entry.artifact,
                  let project = await store.get(entry.taskID)?.projectPath else { continue }
            guard compareCleaning.insert(entry.taskID).inserted else { failed.append(entry.label); continue }
            defer { compareCleaning.remove(entry.taskID) }
            if await AgentWorkspace.discard(project: URL(fileURLWithPath: project), root: entry.taskID, folder: path, branch: branch) {
                discarded.insert(entry.taskID)
            } else { failed.append(entry.label) }
        }
        try? await store.markCompareDiscarded(discarded)
        notifyChanged()
        var text = "\(kept.label) 결과를 남겼어요" // copy:prompt
        if case .worktree(_, let branch, _) = kept.artifact { text += " · 브랜치 \(branch)" }
        let gone = run.entries.filter { discarded.contains($0.taskID) }.map(\.label)
        if !gone.isEmpty { text += " · \(gone.joined(separator: ", ")) 작업 공간을 지웠어요" } // copy:prompt
        if !failed.isEmpty { text += " · \(failed.joined(separator: ", ")) 작업 공간은 지우지 못했어요 · 같은 결과를 다시 고르면 정리를 다시 해요" } // copy:prompt
        return text + "."
    }

    static func removable(_ run: CompareRun, keeping slot: Int) -> [CompareRun.Entry] {
        run.entries.filter { entry in
            guard entry.slot != slot, case .worktree(_, _, let removed) = entry.artifact else { return false }
            return !removed
        }
    }
}

extension AgentWorkspace {
    nonisolated(unsafe) public static var afterNestedCheckForCheck: (@Sendable (String) async -> Void)?
    nonisolated(unsafe) public static var afterAsideRenameForCheck: (@Sendable (String, String) async -> Bool)?
    nonisolated(unsafe) public static var afterSweepListForCheck: (@Sendable (String) -> Void)?
    nonisolated(unsafe) public static var beforeFolderDeletionsForCheck: (@Sendable (String) -> Void)?
    nonisolated(unsafe) public static var beforeSweepForCheck: (@Sendable (String) async -> Void)?
    nonisolated(unsafe) public static var afterRecordHiddenForCheck: (@Sendable (String) async -> Void)?
    nonisolated(unsafe) public static var beforeRenameBackForCheck: (@Sendable (String) async -> Void)?

    static func repositoryTop(_ folder: URL) async -> Bool {
        guard let top = await git(folder, ["rev-parse", "--show-toplevel"]) else { return false }
        guard normalized(top) == normalized(folder.path) else { return false }
        return await git(folder, ["rev-parse", "--verify", "HEAD"]) != nil
    }

    static func discard(project: URL, root: UUID, folder: String, branch: String) async -> Bool {
        let own = self.folder(project: project, root: root)
        guard normalized(folder) == normalized(own.path), branch == self.branch(root: root) else { return false }
        guard await showKilledRecords(project, own: own) else { return false }
        guard let list = await git(project, ["worktree", "list", "--porcelain"]) else { return false }
        let paths = checkedOut(list, branch: branch)
        if paths.isEmpty {
            guard let left = leftAside(own.path), left.isEmpty else { return false }
            guard await recordsGone(project, root: root) else { return false }
        }
        for path in paths {
            guard await ownRecord(project, own: own) == normalized(path) else { return false }
            guard let record = await recordFolder(project, own: own), !locked(record) else { return false }
            guard await nestedWorkTree(project: project, under: path) == false else { return false }
            if let seam = afterNestedCheckForCheck { await seam(path) }
            var info = stat()
            var mark: String?
            if lstat(path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { return false }
                let url = URL(fileURLWithPath: path), tag = String(UUID().uuidString.prefix(8)).lowercased()
                let aside = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".darvis-kept-" + tag).path
                guard let written = await writeRecord(project, root: root, tag: tag, aside: aside) else { return false }
                guard renamex_np(path, aside, UInt32(RENAME_EXCL)) == 0 else {
                    unlink(written)
                    return false
                }
                if let stop = afterAsideRenameForCheck, await stop(path, aside) { return false }
                if let seam = beforeSweepForCheck { await seam(path) }
                guard let staged = hideRecord(record) else {
                    await restore(project, root: root, aside: aside, to: path, repair: true)
                    return false
                }
                if let seam = afterRecordHiddenForCheck { await seam(path) }
                guard !locked(staged), await nestedWorkTree(project: project, under: aside) == false, sweep(aside, expected: info),
                      let gitFile = try? Data(contentsOf: URL(fileURLWithPath: aside + "/.git")), unlink(aside + "/.git") == 0 else {
                    _ = showRecord(staged, at: record)
                    await restore(project, root: root, aside: aside, to: path, repair: true)
                    return false
                }
                guard rmdir(aside) == 0 else {
                    FileManager.default.createFile(atPath: aside + "/.git", contents: gitFile)
                    _ = showRecord(staged, at: record)
                    await restore(project, root: root, aside: aside, to: path, repair: true)
                    return false
                }
                guard showRecord(staged, at: record) else { return false }
                mark = written
            } else if errno != ENOENT {
                return false
            } else if let left = leftAside(path), left.isEmpty {
            } else {
                if let left = leftAside(path), left.count == 1, await asideOwn(project, own: own, aside: left[0]) {
                    await restore(project, root: root, aside: left[0], to: path, repair: false)
                }
                return false
            }
            guard await git(project, ["worktree", "remove", "--force", path]) != nil, !FileManager.default.fileExists(atPath: path) else { return false }
            if let mark, unlink(mark) != 0, errno != ENOENT { return false }
            await dropRecords(project, root: root, aside: path)
        }
        if await branchExists(project: project, root: root) { _ = await git(project, ["branch", "-D", branch]) }
        return await !branchExists(project: project, root: root)
    }

    static func nestedWorkTree(project: URL, under top: String) async -> Bool? {
        guard let list = await gitRaw(project, ["worktree", "list", "--porcelain", "-z"]) else { return nil }
        let real = normalized(top), plain = URL(fileURLWithPath: top).standardizedFileURL.path
        for field in list.split(separator: "\0") where field.hasPrefix("worktree ") {
            let path = String(field.dropFirst("worktree ".count))
            guard below(normalized(path), real) || below(URL(fileURLWithPath: path).standardizedFileURL.path, plain) else { continue }
            var info = stat()
            if lstat(path, &info) == 0 { return true }
            guard errno == ENOENT else { return nil }
        }
        var topInfo = stat()
        if lstat(top, &topInfo) != 0 { return errno == ENOENT ? false : nil }
        var folders = [top]
        while let folder = folders.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
            if folder != top, names.contains(".git") || Set(["HEAD", "refs"]).isSubset(of: names) { return true }
            for name in names {
                let path = folder + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0 else { return nil }
                if info.st_mode & S_IFMT == S_IFDIR { folders.append(path) }
            }
        }
        return false
    }

    static func sweep(_ top: String, expected: stat) -> Bool {
        let fd = open(top, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == expected.st_dev, info.st_ino == expected.st_ino else { return false }
        return sweep(fd, path: top, top: true, links: [])
    }

    struct SweepLink {
        let parent: Int32, name: String, inode: UInt64, device: Int32
    }

    static func inPlace(_ links: [SweepLink]) -> Bool {
        links.allSatisfy { link in
            var info = stat()
            return fstatat(link.parent, link.name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_ino == link.inode && info.st_dev == link.device
        }
    }

    static func hold(_ link: SweepLink) -> SweepLink? {
        let held = ".darvis-sweep-" + String(UUID().uuidString.prefix(8)).lowercased()
        guard renameatx_np(link.parent, link.name, link.parent, held, UInt32(RENAME_EXCL)) == 0 else { return nil }
        var info = stat()
        if fstatat(link.parent, held, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_ino == link.inode, info.st_dev == link.device {
            return SweepLink(parent: link.parent, name: held, inode: link.inode, device: link.device)
        }
        _ = renameatx_np(link.parent, held, link.parent, link.name, UInt32(RENAME_EXCL))
        return nil
    }

    static func sweep(_ fd: Int32, path: String, top: Bool, links: [SweepLink]) -> Bool {
        guard let entries = listing(fd) else { return false }
        let names = Set(entries.map(\.name))
        if top ? !names.contains(".git") : names.contains(".git") || Set(["HEAD", "refs"]).isSubset(of: names) { return false }
        if !top, let seam = afterSweepListForCheck { seam(path) }
        var own = stat()
        guard fstat(fd, &own) == 0 else { return false }
        guard !top, let link = links.last else { return empty(fd, path: path, entries: entries, top: top, device: own.st_dev, links: links) }
        if let seam = beforeFolderDeletionsForCheck { seam(path) }
        let above = Array(links.dropLast())
        guard inPlace(above), let held = hold(link) else { return false }
        if empty(fd, path: path, entries: entries, top: false, device: own.st_dev, links: above + [held]), inPlace(above + [held]),
           unlinkat(held.parent, held.name, AT_REMOVEDIR) == 0 { return true }
        _ = renameatx_np(held.parent, held.name, held.parent, link.name, UInt32(RENAME_EXCL))
        return false
    }

    static func empty(_ fd: Int32, path: String, entries: [(name: String, inode: UInt64)], top: Bool, device: dev_t, links: [SweepLink]) -> Bool {
        for (name, inode) in entries where !(top && name == ".git") {
            var info = stat()
            guard inPlace(links), fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT, inPlace(links) { continue }
                return false
            }
            guard info.st_ino == inode, info.st_dev == device else { return false }
            if info.st_mode & S_IFMT == S_IFDIR {
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard child >= 0 else { return false }
                var opened = stat()
                let link = SweepLink(parent: fd, name: name, inode: inode, device: device)
                let removed = fstat(child, &opened) == 0 && opened.st_ino == inode && opened.st_dev == device
                    && sweep(child, path: path + "/" + name, top: false, links: links + [link])
                close(child)
                guard removed else { return false }
            } else if unlinkat(fd, name, 0) != 0, errno != ENOENT { return false }
        }
        return true
    }

    static func listing(_ fd: Int32) -> [(name: String, inode: UInt64)]? {
        let copy = dup(fd)
        guard copy >= 0 else { return nil }
        guard let dir = fdopendir(copy) else { close(copy); return nil }
        defer { closedir(dir) }
        var entries: [(name: String, inode: UInt64)] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else { return errno == 0 ? entries : nil }
            let name = withUnsafePointer(to: entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
            if name != ".", name != ".." { entries.append((name, UInt64(entry.pointee.d_ino))) }
        }
    }

    static func locked(_ record: URL) -> Bool {
        var info = stat()
        return lstat(record.appendingPathComponent("locked").path, &info) == 0 || errno != ENOENT
    }

    static func hideRecord(_ record: URL) -> URL? {
        let staged = record.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("darvis-kept-record-" + record.lastPathComponent + "-" + String(UUID().uuidString.prefix(8)).lowercased())
        return renamex_np(record.path, staged.path, UInt32(RENAME_EXCL)) == 0 ? staged : nil
    }

    static func showRecord(_ staged: URL, at record: URL) -> Bool {
        renamex_np(staged.path, record.path, UInt32(RENAME_EXCL)) == 0
    }

    static func showKilledRecords(_ project: URL, own: URL) async -> Bool {
        guard let record = await recordFolder(project, own: own) else { return false }
        let common = record.deletingLastPathComponent().deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: common.path) else { return false }
        for name in names where name.hasPrefix("darvis-kept-record-" + own.lastPathComponent + "-") {
            guard showRecord(common.appendingPathComponent(name), at: record) else { return false }
        }
        return true
    }

    @discardableResult
    static func putBack(_ project: URL, aside: String, to path: String) async -> Bool {
        if renamex_np(aside, path, UInt32(RENAME_EXCL)) == 0 { return true }
        _ = await git(project, ["worktree", "repair", aside])
        return false
    }

    static func restore(_ project: URL, root: UUID, aside: String, to path: String, repair: Bool) async {
        let tag = String(UUID().uuidString.prefix(8)).lowercased()
        guard let held = await writeRecord(project, root: root, tag: tag, aside: path) else { return }
        if let seam = beforeRenameBackForCheck { await seam(path) }
        let back = repair ? await putBack(project, aside: aside, to: path) : renamex_np(aside, path, UInt32(RENAME_EXCL)) == 0
        guard back else {
            unlink(held)
            return
        }
        await dropRecords(project, root: root, aside: aside)
    }

    static func keptRecords(_ project: URL) async -> String? {
        guard let common = await git(project, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return nil }
        return URL(fileURLWithPath: common).appendingPathComponent("darvis-kept").path
    }

    static func writeRecord(_ project: URL, root: UUID, tag: String, aside: String) async -> String? {
        guard let folder = await keptRecords(project) else { return nil }
        guard mkdir(folder, 0o700) == 0 || errno == EEXIST else { return nil }
        let name = root.uuidString.lowercased() + "-" + tag, file = folder + "/" + name
        let temp = folder + "/.tmp-" + name + "-" + UUID().uuidString.lowercased()
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        let bytes = Array(aside.utf8)
        let wrote = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard close(fd) == 0, wrote == bytes.count, renamex_np(temp, file, UInt32(RENAME_EXCL)) == 0 else {
            unlink(temp)
            return nil
        }
        return file
    }

    static func recordsGone(_ project: URL, root: UUID) async -> Bool {
        guard let folder = await keptRecords(project) else { return false }
        var info = stat()
        if lstat(folder, &info) != 0 { return errno == ENOENT }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return false }
        let prefix = root.uuidString.lowercased() + "-"
        var gone: [String] = []
        for name in names where name.hasPrefix(prefix) {
            let file = folder + "/" + name
            guard let data = FileManager.default.contents(atPath: file), let aside = String(data: data, encoding: .utf8),
                  aside.hasPrefix("/"), !aside.contains("\0") else { return false }
            if lstat(aside, &info) == 0 { return false }
            guard errno == ENOENT else { return false }
            gone.append(file)
        }
        for file in gone { guard unlink(file) == 0 || errno == ENOENT else { return false } }
        return true
    }

    static func dropRecords(_ project: URL, root: UUID, aside: String) async {
        guard let folder = await keptRecords(project), let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
        let prefix = root.uuidString.lowercased() + "-"
        for name in names where name.hasPrefix(prefix) {
            let file = folder + "/" + name
            if let data = FileManager.default.contents(atPath: file), String(data: data, encoding: .utf8) == aside { unlink(file) }
        }
    }

    static func leftAside(_ path: String) -> [String]? {
        let url = URL(fileURLWithPath: path), parent = url.deletingLastPathComponent().path
        var info = stat()
        if lstat(parent, &info) != 0 { return errno == ENOENT ? [] : nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return nil }
        let prefix = url.lastPathComponent + ".darvis-kept-"
        return names.filter { $0.hasPrefix(prefix) }.map { parent + "/" + $0 }
    }

    static func asideOwn(_ project: URL, own: URL, aside: String) async -> Bool {
        var info = stat()
        guard lstat(aside, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              lstat(aside + "/.git", &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let text = try? String(contentsOfFile: aside + "/.git", encoding: .utf8),
              let line = text.split(separator: "\n").first, line.hasPrefix("gitdir: "),
              let record = await recordFolder(project, own: own) else { return false }
        let gitdir = URL(fileURLWithPath: String(line.dropFirst("gitdir: ".count)), relativeTo: URL(fileURLWithPath: aside + "/"))
        return normalized(gitdir.standardizedFileURL.path) == normalized(record.path)
    }

    static func below(_ path: String, _ folder: String) -> Bool {
        path != folder && path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    static func recordFolder(_ project: URL, own: URL) async -> URL? {
        guard let common = await git(project, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return nil }
        return URL(fileURLWithPath: common).appendingPathComponent("worktrees").appendingPathComponent(own.lastPathComponent)
    }

    static func ownRecord(_ project: URL, own: URL) async -> String? {
        guard let record = await recordFolder(project, own: own)?.appendingPathComponent("gitdir") else { return nil }
        guard let gitdir = try? String(contentsOf: record, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let file = URL(fileURLWithPath: gitdir, relativeTo: record.deletingLastPathComponent()).standardizedFileURL
        guard file.lastPathComponent == ".git" else { return nil }
        return normalized(file.deletingLastPathComponent().path)
    }

    public static func registeredForCheck(_ porcelain: String, path: String, branch: String) -> Bool { registered(porcelain, path: path, branch: branch) }

    static func registered(_ porcelain: String, path: String, branch: String) -> Bool {
        checkedOut(porcelain, branch: branch).contains { normalized($0) == normalized(path) }
    }

    static func checkedOut(_ porcelain: String, branch: String) -> [String] {
        porcelain.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n").map(String.init)
            guard let tree = lines.first(where: { $0.hasPrefix("worktree ") })?.dropFirst("worktree ".count),
                  lines.contains("branch refs/heads/\(branch)") else { return nil }
            return String(tree)
        }
    }
}
