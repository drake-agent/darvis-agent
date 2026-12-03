import Foundation
import Darwin
import DarvisCore

public struct AsideBrowser: Sendable {
    private let executable: URL
    private let timeout: TimeInterval
    private let network: PublicNetwork
    public init(executable: URL? = nil, timeout: TimeInterval = 75, network: PublicNetwork = .live) {
        self.executable = executable ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".aside/cli/Aside CLI.app/Contents/MacOS/aside")
        self.timeout = timeout
        self.network = network
    }

    public func search(_ query: String) async throws -> [SearchHit] {
        guard PublicWebSearch.validQuery(query) else { throw DarvisError.invalidRequest }
        let reply = try await call(operation: "search", value: query)
        guard let hits = reply.hits, hits.count <= 6 else { throw Self.invalidReply }
        var seen = Set<URL>()
        return try hits.map { hit in
            let url = try Self.sourceURL(hit.url, allowSearchRedirect: true)
            guard !hit.title.isEmpty, hit.title.utf8.count <= 1200, hit.context.utf8.count <= 8000 else { throw Self.invalidReply }
            return SearchHit(title: hit.title, url: url, context: hit.context)
        }.filter { seen.insert($0.url).inserted }
    }

    public func read(_ url: URL) async throws -> WebPageContent {
        let page = try await PublicPageReader.read(try Self.pageURL(url), publicNetworkOnly: true, network: network)
        _ = try Self.sourceURL(page.sourceURL.absoluteString, allowSearchRedirect: false)
        return page
    }

    public static func pageURL(_ url: URL) throws -> URL {
        let checked = try sourceURL(url.absoluteString, allowSearchRedirect: true)
        guard checked.host!.lowercased() == "www.google.com" else { return checked }
        let items = URLComponents(url: checked, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let target = ["url", "q"].lazy.compactMap({ name in items.first { $0.name == name }?.value }).first else { throw invalidReply }
        return try sourceURL(target, allowSearchRedirect: false)
    }

    public static func sourceURL(_ value: String, allowSearchRedirect: Bool) throws -> URL {
        let url = try WebReadCommand.validatedURL(value)
        let host = url.host!.lowercased()
        if host == "google.com" || host.hasSuffix(".google.com") {
            guard allowSearchRedirect, host == "www.google.com", ["/goto", "/url"].contains(url.path) else { throw invalidReply }
        }
        return url
    }

    private func call(operation: String, value: String) async throws -> Reply {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw DarvisError.unsupported("Aside CLI 없음 · Aside와 공식 CLI 설치 필요")
        }
        try Task.checkCancellation()
        let marker = "DARVIS_ASIDE_\(UUID().uuidString) "
        let input = try JSONSerialization.data(withJSONObject: ["operation": operation, "value": value, "marker": marker], options: [.sortedKeys])
        let script = "const request = \(String(decoding: input, as: UTF8.self));\n" + Self.script
        let child = AsideProcess()
        let data = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await child.run(executable: executable, script: script, timeout: timeout)
        } onCancel: { Task { await child.cancel() } }
        try Task.checkCancellation()
        return try Self.decode(data, marker: marker)
    }

    private struct Reply: Decodable {
        struct Hit: Decodable { let title: String; let url: String; let context: String }
        let hits: [Hit]?
        let error: String?
    }
    private static func decode(_ data: Data, marker: String) throws -> Reply {
        guard data.count <= 256_000, let output = String(data: data, encoding: .utf8) else { throw invalidReply }
        let frames = output.components(separatedBy: .newlines).filter { $0.hasPrefix(marker) }
        guard frames.count == 1 else {
            throw DarvisError.transport("Aside 검색 응답 없음 · Mac의 Aside 설정·연결 확인")
        }
        let reply: Reply
        do { reply = try JSONDecoder().decode(Reply.self, from: Data(frames[0].dropFirst(marker.count).utf8)) }
        catch { throw invalidReply }
        if let error = reply.error {
            if error == "blocked" { throw DarvisError.unsupported("검색 사이트 접근 확인 필요 · Mac의 Aside에서 확인") }
            throw DarvisError.unsupported("Aside 검색 결과·본문 읽기 실패 · 다른 검색어로 다시")
        }
        return reply
    }
    private static var invalidReply: DarvisError { .unsupported("Aside 응답의 출처나 형식을 확인하지 못해 사용하지 않았어요.") }

    private static let script = #"""
function safeURL(value, base) {
  const u = new URL(value, base);
  u.hash = '';
  const labels = u.hostname.toLowerCase().split('.');
  if(u.protocol !== 'https:' || u.username || u.password || u.port || labels.length < 2 ||
     !labels.every(x => /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(x)) ||
     !/[a-z]/.test(labels.at(-1)) || ['local','localhost','internal','test','invalid','example','onion'].includes(labels.at(-1))) throw Error('unsafe');
  return u.href;
}
let owned;
try {
  owned = await openTab('https://www.google.com/search?q='+encodeURIComponent(request.value)+'&safe=active&num=10');
  let state = await snapshot(owned, {interactive: true});
  for(let attempt=0; attempt<3; attempt++) {
    if(/- link ".*?" \[ref=e\d+\]:\n\s+- heading [^\n]*\[level=3\]/.test(state.tree)) break;
    if(/unusual traffic|verify you are human|captcha|access denied/i.test(state.tree) || owned.url().includes('/sorry/')) throw Error('blocked');
    await sleep(800);
    state = await snapshot(owned, {interactive: true});
  }
  const current = new URL(owned.url());
  if(current.hostname !== 'www.google.com' || current.pathname !== '/search') throw Error('blocked');
  const matches = [...state.tree.matchAll(/- link (".*?") \[ref=(e\d+)\]:\n\s+- heading [^\n]*\[level=3\]/g)];
  const hits=[];
  for(const m of matches.slice(0,6)) {
    try {
      const url = safeURL(await owned.locator(m[2]).getAttribute('href'), current.href);
      const u = new URL(url);
      if((u.hostname==='google.com'||u.hostname.endsWith('.google.com')) && !(u.hostname==='www.google.com'&&['/goto','/url'].includes(u.pathname))) continue;
      const next = matches.find(x=>x.index>m.index)?.index ?? m.index+1200;
      hits.push({title:JSON.parse(m[1]).slice(0,200),url,context:state.tree.slice(m.index,Math.min(next,m.index+1200))});
    } catch {}
  }
  console.log(request.marker+JSON.stringify({hits}));
} catch(error) {
  console.log(request.marker+JSON.stringify({error:error?.message==='blocked'?'blocked':'unreadable'}));
} finally {
  if(owned) await closeTab(owned);
}
"""#
}

private actor AsideProcess {
    private var child: pid_t?
    private var continuation: CheckedContinuation<Data, Error>?
    private var output = Data()
    private var errorBytes = 0
    private var status: Int32?
    private var outputEnded = false
    private var errorEnded = false
    private var cancelled = false
    private var timer: Task<Void, Never>?

    func run(executable: URL, script: String, timeout: TimeInterval) async throws -> Data {
        guard !cancelled else { throw CancellationError() }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let spawned: ProcessGroup.Spawned
            do {
                spawned = try ProcessGroup.spawn(executable: executable, arguments: ["repl", "--host", "local", script],
                                                 environment: ProcessInfo.processInfo.environment,
                                                 directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath), failure: "Aside CLI 실행 실패")
            } catch { finish(.failure(DarvisError.transport("Aside CLI 실행 실패"))); return }
            close(spawned.stdin)
            child = spawned.pid
            let stdout = FileHandle(fileDescriptor: spawned.stdout, closeOnDealloc: true)
            let stderr = FileHandle(fileDescriptor: spawned.stderr, closeOnDealloc: true)
            Task.detached {
                let status = await ProcessGroup.exitStatus(spawned.pid) ?? -1
                await self.exited(status)
            }
            Task.detached {
                while true {
                    let data = await stdout.availableDataOffPool()
                    if data.isEmpty { await self.eof(isError: false); break }
                    await self.receive(data, isError: false)
                }
            }
            Task.detached {
                while true {
                    let data = await stderr.availableDataOffPool()
                    if data.isEmpty { await self.eof(isError: true); break }
                    await self.receive(data, isError: true)
                }
            }
            timer = Task {
                do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                self.finish(.failure(DarvisError.transport("Aside 응답 시간 지남 · Mac의 Aside 상태 확인")))
            }
        }
    }
    func cancel() { cancelled = true; finish(.failure(CancellationError())) }
    private func receive(_ data: Data, isError: Bool) {
        guard continuation != nil else { return }
        if isError { errorBytes += data.count } else { output.append(data) }
        if output.count > 256_000 || errorBytes > 32_000 { finish(.failure(DarvisError.invalidRequest)) }
    }
    private func exited(_ status: Int32) { self.status = status; completeIfReady() }
    private func eof(isError: Bool) {
        if isError { errorEnded = true } else { outputEnded = true }
        completeIfReady()
    }
    private func completeIfReady() {
        guard let status, outputEnded, errorEnded else { return }
        if status == 0 { finish(.success(output)) }
        else { finish(.failure(DarvisError.transport("Aside 실행 실패 · Mac의 Aside 연결 확인"))) }
    }
    private func finish(_ result: Result<Data, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.cancel(); timer = nil
        if let child { Task.detached { await ProcessGroup.stop(pid: child) } }
        continuation.resume(with: result)
    }
}
