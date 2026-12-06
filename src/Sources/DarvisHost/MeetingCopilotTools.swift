import Foundation
import DarvisCore

public enum MeetingCopilotTools {
    public static let readOnlyNames: Set<String> = [
        "dasks_status", "dasks_turns", "dasks_ready", "dasks_doing",
        "recall", "read_page", "find_files", "calendar_events",
        "list_goals", "list_waits", "list_routines", "list_playbooks", "list_triggers",
        "setting_options", "darvis_self_status", "get_weather", "calculate", "current_apps"
    ]

    public static let liveActionToolNames: Set<String> = readOnlyNames.union([
        "look_at_screen", "read_screen_text", "read_lines", "list_elements", "point_at",
        "open_in_browser", "open_app", "open_any_app", "open_file", "arrange_windows",
        "scroll", "click", "type_text", "press_key", "press_element",
        "textedit_new_document", "textedit_write", "live_page", "canvas_diagram", "set_plan"
    ])

    public static let searchProjectCodeTool = "search_project_code"
    public static let readProjectFileTool = "read_project_file"

    private static let skippedDirs: Set<String> = [
        ".git", ".build", ".swiftpm", "DerivedData", "node_modules", ".venv", "venv",
        "Pods", "build", "dist", ".next", "__pycache__", "ocr", ".claude", ".t3"
    ]

    private static let blockedExtensions: Set<String> = [
        "pem", "key", "p8", "p12", "pfx", "jks", "keystore", "mobileprovision", "cer", "der",
        "sqlite", "sqlite3", "db", "png", "jpg", "jpeg", "gif", "webp", "mp4", "mov", "m4a", "wav", "zip", "dmg", "ipa"
    ]

    public static func makeResearchServer(tools: ConversationTools,
                                          allowedProjects: @escaping @Sendable () async -> [String]) -> ConversationMCPServer {
        ConversationMCPServer(
            tools: tools,
            allowedToolNames: readOnlyNames,
            extraTools: projectExtraTools(allowedProjects: allowedProjects)
        )
    }

    public static func makeActionServer(tools: ConversationTools,
                                        allowedProjects: @escaping @Sendable () async -> [String]) -> ConversationMCPServer {
        ConversationMCPServer(
            tools: tools,
            allowedToolNames: liveActionToolNames,
            extraTools: projectExtraTools(allowedProjects: allowedProjects)
        )
    }

    public static func makeActionPrompt(query: String, context: String) -> String {
        let trimmedContext = context.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmedContext.isEmpty
            ? "요청: \(query)" // copy:prompt
            : "최근 회의 맥락:\n\(trimmedContext)\n\n요청: \(query)" // copy:prompt
        return """
        [회의 중 실제 화면 실행 모드 · 무음]
        너는 회의 중에 카드만 적어 두는 게 아니라, 실제 Mac 화면에서 직접 일해 주는 Darvis 어시스턴트야.
        요청을 이루기 위해 필요한 도구를 망설이지 말고 바로 써서 화면에서 실행해:
        - 웹·문서·PR 열기: mcp__darvis__open_in_browser (또는 WebSearch로 주소 찾은 뒤 바로 브라우저에서 열기)
        - 앱·파일·창 제어: mcp__darvis__open_app, open_any_app, find_files + open_file, arrange_windows
        - 지금 화면 확인·조작: mcp__darvis__look_at_screen, read_screen_text, list_elements, press_element, click, type_text, scroll, point_at
        - 화면 위 실시간 정리/시각화: mcp__darvis__live_page, canvas_diagram, textedit_new_document/textedit_write
        - 조회: WebSearch, WebFetch, dasks_status/doing/ready/turns, recall, search_project_code, read_project_file, calendar_events

        규칙:
        1. 회의 중이므로 소리 내어 말하지 않고 화면에서 조용히 실행해.
        2. 보내기·결제·삭제·외부 전송처럼 되돌리기 어려운 동작은 도구의 승인 절차에 맡기고, 임의로 우회하지 마.
        3. 실행이 끝나면 실제로 화면에서 무엇을 했는지 1~2문장의 쉬운 한국어로 간결하게 보고해.
        4. 비밀번호·토큰·인증키는 절대 입력하거나 출력하지 마.

        \(body)
        """ // copy:prompt
    }

    public static func makeResearchPrompt(query: String, context: String) -> String {
        let trimmedContext = context.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmedContext.isEmpty
            ? "요청: \(query)" // copy:prompt
            : "최근 회의 맥락:\n\(trimmedContext)\n\n요청: \(query)" // copy:prompt
        return """
        [회의 중 무음 리서치 모드]
        너는 회의 중 화면 옆에서 조용히 조사·팩트체크·조회해 주는 Darvis 어시스턴트야.
        필요하면 읽기 전용 도구를 직접 써서 실제로 확인한 뒤 답해:
        - 웹 검색·최신 정보·팩트체크: WebSearch, WebFetch, mcp__darvis__read_page
        - Dasks 보드 현황·진행 중/대기 중 카드: mcp__darvis__dasks_status, dasks_doing, dasks_ready, dasks_turns
        - 이전 대화·기억·one-memory 프로젝트 결정/기록: mcp__darvis__recall
        - 로컬 코드/레포 확인: mcp__darvis__search_project_code, mcp__darvis__read_project_file, mcp__darvis__find_files
        - 일정·목표·루틴: mcp__darvis__calendar_events, list_goals, list_waits, list_routines

        규칙:
        1. 어떤 변경·전송·생성도 하지 마(읽기 전용).
        2. 확인한 핵심 사실과 근거만 1~3문장의 쉬운 한국어로 간결하게 답해.
        3. 도구로 확인되지 않은 사실은 지어내지 말고 확인되지 않았다고 말해.
        4. 비밀번호·토큰·인증키는 절대 출력하지 마.

        \(body)
        """ // copy:prompt
    }

    public static func preFetchFallbackContext(query: String, tools: ConversationTools) async -> String {
        var sections: [String] = []
        if let recalled = try? await tools.perform(.recall(query)), !recalled.isEmpty {
            sections.append("[기억·이전 기록 조회 결과]\n\(String(recalled.prefix(1_800)))") // copy:prompt
        }
        let lowered = query.lowercased()
        let wantsDasks = ["dasks", "보드", "카드", "진행", "작업", "상태", "대기"].contains { lowered.contains($0) }
        if wantsDasks {
            if let status = try? await tools.perform(.dasksStatus(app: nil)), !status.isEmpty {
                sections.append("[Dasks 보드 상태]\n\(String(status.prefix(1_500)))") // copy:prompt
            }
            if let doing = try? await tools.perform(.dasksDoing(app: nil, card: nil)), !doing.isEmpty {
                sections.append("[Dasks 진행 중 카드]\n\(String(doing.prefix(1_500)))") // copy:prompt
            }
        }
        return SecretText.redact(sections.joined(separator: "\n\n")).text
    }

    public static func projectExtraTools(allowedProjects: @escaping @Sendable () async -> [String]) -> [ConversationMCPServer.ExtraTool] {
        [
            ConversationMCPServer.ExtraTool(
                name: searchProjectCodeTool,
                definitionBuilder: {
                    [
                        "name": searchProjectCodeTool,
                        "description": "허용된 로컬 프로젝트 폴더 안의 코드·문서에서 키워드를 읽기 전용으로 검색한다(최대 20건).", // copy:prompt
                        "inputSchema": [
                            "type": "object",
                            "properties": [
                                "query": ["type": "string", "description": "찾을 단어 또는 심볼 이름"], // copy:prompt
                                "project": ["type": "string", "description": "특정 프로젝트 이름(비우면 허용된 프로젝트 전체)"] // copy:prompt
                            ],
                            "required": ["query", "project"],
                            "additionalProperties": false
                        ]
                    ]
                },
                handler: { data in
                    let args = Self.parseJSONObject(data)
                    let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let project = (args["project"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !query.isEmpty, query.count <= 200 else {
                        return ("검색어(query)를 입력해 주세요.", false) // copy:prompt
                    }
                    let roots = await allowedProjects()
                    return Self.searchCode(query: query, projectFilter: project, allowedRoots: roots)
                }
            ),
            ConversationMCPServer.ExtraTool(
                name: readProjectFileTool,
                definitionBuilder: {
                    [
                        "name": readProjectFileTool,
                        "description": "허용된 로컬 프로젝트 폴더 안의 텍스트·소스 파일 일부를 읽기 전용으로 읽는다(최대 120줄).", // copy:prompt
                        "inputSchema": [
                            "type": "object",
                            "properties": [
                                "path": ["type": "string", "description": "search_project_code가 돌려준 파일 경로"], // copy:prompt
                                "start_line": ["type": "integer", "description": "시작 줄 번호(1부터)"], // copy:prompt
                                "line_count": ["type": "integer", "description": "읽을 줄 수(1–120)"] // copy:prompt
                            ],
                            "required": ["path", "start_line", "line_count"],
                            "additionalProperties": false
                        ]
                    ]
                },
                handler: { data in
                    let args = Self.parseJSONObject(data)
                    let path = (args["path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let startLine = (args["start_line"] as? NSNumber)?.intValue ?? 1
                    let lineCount = (args["line_count"] as? NSNumber)?.intValue ?? 60
                    guard !path.isEmpty else {
                        return ("파일 경로(path)를 입력해 주세요.", false) // copy:prompt
                    }
                    let roots = await allowedProjects()
                    return Self.readFile(path: path, startLine: startLine, lineCount: lineCount, allowedRoots: roots)
                }
            )
        ]
    }

    public static func searchCode(query: String, projectFilter: String = "", allowedRoots: [String]) -> (text: String, success: Bool) {
        let normalizedRoots = normalizeRoots(allowedRoots)
        guard !normalizedRoots.isEmpty else {
            return ("허용된 로컬 프로젝트 폴더가 없어요.", false) // copy:prompt
        }
        let targetRoots: [String]
        if projectFilter.isEmpty {
            targetRoots = normalizedRoots
        } else {
            let needle = projectFilter.lowercased()
            let matched = normalizedRoots.filter { root in
                URL(fileURLWithPath: root).lastPathComponent.lowercased().contains(needle) || root.lowercased().contains(needle)
            }
            targetRoots = matched.isEmpty ? normalizedRoots : matched
        }

        let needle = query.lowercased()
        let fm = FileManager.default
        var matches: [String] = []
        var visitedFiles = 0
        let maxFiles = 2_500
        let maxMatches = 20

        outer: for root in targetRoots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            let rootName = rootURL.lastPathComponent
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            while let next = enumerator.nextObject() as? URL {
                let name = next.lastPathComponent
                if let values = try? next.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) {
                    if values.isDirectory == true {
                        if skippedDirs.contains(name) || name.hasPrefix(".") {
                            enumerator.skipDescendants()
                        }
                        continue
                    }
                    if values.isSymbolicLink == true { continue }
                    guard values.isRegularFile == true else { continue }
                    if let size = values.fileSize, size > 512 * 1024 { continue }
                }
                guard !isBlockedFile(next) else { continue }
                let resolved = next.resolvingSymlinksInPath().standardizedFileURL.path
                guard isPath(resolved, inside: root) else { continue }

                visitedFiles += 1
                if visitedFiles > maxFiles { break outer }

                guard let data = try? Data(contentsOf: next),
                      !data.contains(0),
                      let content = String(data: data, encoding: .utf8) else { continue }
                guard content.lowercased().contains(needle) else { continue }

                let rel = String(resolved.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let lines = content.components(separatedBy: .newlines)
                for (index, line) in lines.enumerated() where line.lowercased().contains(needle) {
                    let snippet = SecretText.redact(line.trimmingCharacters(in: .whitespaces)).text
                    matches.append("\(rootName)/\(rel):\(index + 1): \(String(snippet.prefix(160)))")
                    if matches.count >= maxMatches { break outer }
                }
            }
        }

        guard !matches.isEmpty else {
            return ("'\(query)'에 맞는 코드를 허용된 프로젝트에서 찾지 못했어요.", true) // copy:prompt
        }
        let body = matches.joined(separator: "\n")
        return (String(body.prefix(4_000)), true)
    }

    public static func readFile(path: String, startLine: Int = 1, lineCount: Int = 60, allowedRoots: [String]) -> (text: String, success: Bool) {
        let normalizedRoots = normalizeRoots(allowedRoots)
        guard !normalizedRoots.isEmpty else {
            return ("허용된 로컬 프로젝트 폴더가 없어요.", false) // copy:prompt
        }
        let candidateURLs = resolveCandidates(path: path, roots: normalizedRoots)
        guard let target = candidateURLs.first(where: { url in
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            return FileManager.default.fileExists(atPath: resolved)
                && normalizedRoots.contains(where: { isPath(resolved, inside: $0) })
        }) else {
            return ("허용된 프로젝트 안에서 해당 파일을 찾지 못했어요.", false) // copy:prompt
        }
        let resolvedURL = target.resolvingSymlinksInPath().standardizedFileURL
        guard !isBlockedFile(resolvedURL) else {
            return ("보안상 민감하거나 바이너리인 파일은 읽지 않아요.", false) // copy:prompt
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path)
        if let size = attrs?[.size] as? Int, size > 1_024 * 1024 {
            return ("파일이 너무 커서 읽지 않았어요(1 MB 제한).", false) // copy:prompt
        }
        guard let data = try? Data(contentsOf: resolvedURL), !data.contains(0),
              let content = String(data: data, encoding: .utf8) else {
            return ("텍스트 파일로 읽지 못했어요.", false) // copy:prompt
        }
        let lines = content.components(separatedBy: .newlines)
        let first = max(1, min(startLine, max(1, lines.count)))
        let count = max(1, min(lineCount, 120))
        let last = min(lines.count, first + count - 1)
        let slice = (first...last).map { num in
            "L\(num): \(SecretText.redact(lines[num - 1]).text)"
        }.joined(separator: "\n")
        return (String(slice.prefix(6_000)), true)
    }

    private static func parseJSONObject(_ data: Data?) -> [String: Any] {
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private static func normalizeRoots(_ roots: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in roots {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let resolved = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().standardizedFileURL.path
            if seen.insert(resolved).inserted { out.append(resolved) }
        }
        return out
    }

    private static func resolveCandidates(path: String, roots: [String]) -> [URL] {
        if path.hasPrefix("/") {
            return [URL(fileURLWithPath: path)]
        }
        var out: [URL] = []
        for root in roots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            let rootName = rootURL.lastPathComponent
            if path.hasPrefix(rootName + "/") {
                let rel = String(path.dropFirst(rootName.count + 1))
                out.append(rootURL.appendingPathComponent(rel))
            }
            out.append(rootURL.appendingPathComponent(path))
        }
        return out
    }

    private static func isPath(_ path: String, inside root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private static func isBlockedFile(_ url: URL) -> Bool {
        let components = url.pathComponents
        for component in components {
            if component.hasPrefix(".") && component != "." && component != ".." { return true }
            if skippedDirs.contains(component) { return true }
        }
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if blockedExtensions.contains(ext) { return true }
        let sensitiveTokens = [".env", "secret", "credential", "keychain", "id_rsa", "id_ed25519", "cookies", "token"]
        return sensitiveTokens.contains { name.contains($0) }
    }
}
