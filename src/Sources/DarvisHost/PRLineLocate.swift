#if os(macOS)
import AppKit
import ApplicationServices
import DarvisCore
import DarvisChrome

public enum PRLineLocate {
    public static let chromeIDs: Set<String> = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
                                                "com.google.Chrome.canary"]
    public static let viewTimeout: TimeInterval = 6
    public static let postTimeout: TimeInterval = 20
    public static let axBudget: TimeInterval = 1.2

    public static let ghMissing = "gh 없음 · 코멘트 못 함"
    public static let headUnknown = "화면의 커밋 못 읽음 · 코멘트 안 함"

    public static func locate(bridge: PRLineNote.PageRead?, ax: PRLineNote.PageRead?,
                              files: (TaskPRFollow.Target) async -> [String]?) async -> PRLineNote.Resolution? {
        if let bridge, bridge.changed == true, let page = bridge.url.flatMap(PRLineNote.diffPage) {
            return .unresolved(page.target, PRLineNote.pageChanged)
        }
        let reads = [bridge, ax].compactMap { $0 }.filter { $0.url.flatMap(PRLineNote.diffPage) != nil }
        guard let any = reads.first, let page = any.url.flatMap(PRLineNote.diffPage) else { return nil }
        if reads.contains(where: { $0.url.flatMap(PRLineNote.diffPage)?.target != page.target }) {
            return .unresolved(page.target, PRLineNote.pageChanged)
        }
        let allPaths = reads.flatMap { $0.paths ?? [] }
        var extra: [String] = []
        func resolveAll() -> [PRLineNote.Resolution] { reads.compactMap { PRLineNote.resolve($0, extraPaths: allPaths + extra) } }
        var resolved = resolveAll()
        if resolved.contains(where: PRLineNote.needsPaths), let listed = await files(page.target) {
            extra = listed
            resolved = resolveAll()
        }
        let lines = resolved.compactMap { if case .line(let line) = $0 { line } else { nil } }
        if lines.count == 2, lines[0] != lines[1] { return .unresolved(page.target, PRLineNote.pageChanged) }
        let pointed = reads.firstIndex { !($0.row ?? []).isEmpty || $0.pointer != nil || $0.pointed == true } ?? 0
        guard pointed < resolved.count else { return resolved.first }
        guard case .line(var line) = resolved[pointed] else { return resolved[pointed] }
        if let bridge, bridge.url.flatMap(PRLineNote.diffPage)?.target == page.target,
           let head = bridge.head, head.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) != nil {
            line.head = head
        }
        return .line(line)
    }

    @MainActor public static func current(at point: CGPoint, run: @escaping ChildProcess.Run) async -> PRLineNote.Resolution? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, chromeIDs.contains(id) else { return nil }
        let pid = app.processIdentifier
        async let ax = AXIsProcessTrusted() ? Task.detached { accessibilityRead(pid: pid, at: point) }.value : nil
        async let bridgeRead = ChromeTabReader.prLine()
        let (axRead, bridge) = await (ax, bridgeRead)
        let gh = GitHubCLI.locateGH()
        return await locate(bridge: bridge, ax: axRead, files: { await view($0, gh: gh, run: run)?.paths })
    }

    static func command(_ gh: String, _ arguments: [String]) -> ChildProcess.Command {
        .init(executable: URL(fileURLWithPath: gh), arguments: arguments, environment: GitHubCLI.commandEnvironment(), input: Data())
    }

    public static func view(_ target: TaskPRFollow.Target, gh: String?, run: ChildProcess.Run) async -> (head: String, paths: [String])? {
        guard let gh else { return nil }
        let result = await run(command(gh, PRLineNote.viewArguments(target)), viewTimeout)
        guard result.status == 0 else { return nil }
        return PRLineNote.parseView(result.output)
    }

    public static func postComment(_ line: PRLineNote.Line, words: String, gh: String?, run: ChildProcess.Run,
                                   log: PRCommentSendLog? = nil) async -> String? {
        guard PRLineNote.commentable(words) else { return PRLineNote.secretRefused }
        guard let gh else { return ghMissing }
        guard let head = line.head, head.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) != nil else { return headUnknown }
        var record: UUID?
        if let log {
            do { record = try log.begin(line, head: head, words: words) } catch { return recordFailed }
            guard record != nil else { return PRLineNote.postUnknown }
        }
        let result = await run(command(gh, PRLineNote.commentArguments(line, body: words, head: head)), postTimeout)
        if let log, let record { log.finish(record, posted: result.status == 0) }
        return result.status == 0 ? nil : PRLineNote.postUnknown
    }

    public static let recordFailed = "보내기 기록 못 남김 · 코멘트 안 함"

    public static func accessibilityRead(pid: pid_t, at point: CGPoint) -> PRLineNote.PageRead? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let deadline = Deadline(seconds: axBudget)
        var url: String?
        if let window = attribute(app, kAXFocusedWindowAttribute).map({ $0 as! AXUIElement }) { url = webAreaURL(in: window, until: deadline) }
        guard let url, PRLineNote.diffPage(url) != nil else { return nil }
        var hovered: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hovered) == .success, let hovered else {
            return PRLineNote.PageRead(url: url)
        }
        var chain: [AXUIElement] = [hovered]
        var row: AXUIElement?
        for _ in 0..<12 where !deadline.expired {
            guard let current = chain.last else { break }
            if (attribute(current, kAXRoleAttribute) as? String) == (kAXRowRole as String) { row = current; break }
            guard let parent = attribute(current, kAXParentAttribute) else { break }
            chain.append(parent as! AXUIElement)
        }
        guard let row, !deadline.expired else { return PRLineNote.PageRead(url: url) }
        let cells = children(row)
        let anchors = cells.map(anchors(in:))
        var pointer: String?
        var pointed = false
        if var index = cells.firstIndex(where: { cell in chain.contains { CFEqual($0, cell) } }) {
            pointed = true
            let stop = cells.count >= 4 && index >= cells.count / 2 ? (cells.count + 1) / 2 : 0
            while index >= stop {
                if anchors[index].count == 1 { pointer = anchors[index][0]; break }
                if anchors[index].count > 1 { break }
                index -= 1
            }
        }
        var flat: [String] = []
        for anchor in anchors.joined() where !flat.contains(anchor) { flat.append(anchor) }
        return PRLineNote.PageRead(url: url, row: Array(flat.prefix(8)), pointer: pointer, pointed: pointed)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private static func webAreaURL(in window: AXUIElement, until deadline: Deadline) -> String? {
        var queue = [window], seen = 0
        while !queue.isEmpty, seen < 400, !deadline.expired {
            let element = queue.removeFirst()
            seen += 1
            if (attribute(element, kAXRoleAttribute) as? String) == "AXWebArea" {
                if let url = attribute(element, kAXURLAttribute) {
                    if CFGetTypeID(url) == CFURLGetTypeID() { return (url as! URL).absoluteString }
                    if let text = url as? String { return text }
                }
                return nil
            }
            queue += children(element)
        }
        return nil
    }

    private static func anchors(in cell: AXUIElement) -> [String] {
        var found: [String] = []
        for element in [cell] + children(cell) {
            guard let id = attribute(element, "AXDOMIdentifier") as? String, case .one? = PRLineNote.anchor(id), !found.contains(id) else { continue }
            found.append(id)
        }
        return found
    }
}
#endif
