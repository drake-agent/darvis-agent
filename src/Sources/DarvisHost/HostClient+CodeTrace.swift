import Foundation
import DarvisCore

extension HostClient {
    public func startCodeTrace(_ trace: CodeTraceRequest) async throws -> TaskRecord {
        if let existing = await store.all().first(where: { $0.requestID == trace.requestID }) { return existing }
        guard let app = await store.get(trace.app), app.kind.isCodingAgent, let project = app.projectPath,
              let url = app.previewURL ?? trace.url else {
            throw DarvisError.unsupported("코드를 찾을 앱 작업 없음 · 다시 표시하고 말하기")
        }
        _ = try await terminalDirectory(app)
        let kind: TaskKind = app.kind == .claude ? .claude : .codex
        var picture = trace.picture
        picture.number = 1
        let prompt = CodeTrace.prompt(words: trace.words, url: url, picture: picture.marker(english: false),
                                      brief: trace.brief.map(SecretText.scrub).flatMap { SecretText.refusesCodingSend($0, paths: []) ? nil : $0 })
        var request = TaskRequest(requestID: trace.requestID, kind: kind, prompt: prompt, target: kind.agent.title, projectPath: project)
        request.agentMode = AgentMode.review.rawValue
        request.attachments = [picture]
        request.traceOf = app.id
        request.codexPrompt = CodexPromptDraft(original: prompt, text: prompt)
        if kind == .codex { return acknowledged(try await acceptCodex(request)) }
        return acknowledged(try await accept(request))
    }

    func traceDirectory(_ record: TaskRecord) async throws -> URL {
        guard let id = record.traceOf, let app = await store.get(id) else {
            throw DarvisError.unsupported("코드를 찾을 앱 작업 없음")
        }
        return try await terminalDirectory(app)
    }

    func finishCodeTrace(_ record: TaskRecord, text: String) async {
        guard record.traceOf != nil else { return }
        let folder: URL
        do { folder = try await traceDirectory(record) } catch {
            persistenceFaults[record.id] = error.localizedDescription
            do { try await store.setCodeTrace(record.id, snippets: []) } catch { persistenceFaults[record.id] = error.localizedDescription }
            return
        }
        let snippets = CodeTrace.parse(text).compactMap { entry -> CodeTraceSnippet? in
            guard let found = CodeTrace.snippet(folder: folder, path: entry.path, line: entry.line),
                  !SecretText.refusesCodingSend(found.text + "\n" + entry.why) else { return nil }
            return CodeTraceSnippet(path: entry.path, line: entry.line, start: found.start, snippet: found.text, why: entry.why)
        }
        do { try await store.setCodeTrace(record.id, snippets: snippets) } catch {
            persistenceFaults[record.id] = error.localizedDescription
        }
        notifyChanged()
    }
}
