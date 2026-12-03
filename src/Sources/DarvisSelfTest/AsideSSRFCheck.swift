import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func asideSSRFCheck(_ root: URL) async throws {
        let directory = root.appendingPathComponent("ssrf")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = directory.appendingPathComponent("browser.py")
        try Data(asideBrowserFixture.utf8).write(to: fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        try Data(ssrfWeb.utf8).write(to: directory.appendingPathComponent("web.json"))
        let log = directory.appendingPathComponent("requests")
        let web = try JSONDecoder().decode([String: StubWeb.Page].self, from: Data(ssrfWeb.utf8))
        let browser = AsideBrowser(executable: fixture, timeout: 5, network: StubWeb.network(web))
        func privateRequests() -> [String] {
            let lines = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
            return (lines + StubWeb.sent).filter { ssrfPrivateHosts.contains(URL(string: $0)?.host ?? "") }
        }
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) { if !value { failures.append(label) } }

        try? FileManager.default.removeItem(at: log); StubWeb.reset()
        let redirect = try? await browser.read(URL(string: "https://example.com/ssrf-redirect")!)
        expect(privateRequests().isEmpty, "redirect: zero requests to the private address (sent: \(privateRequests()))")
        expect(redirect == nil, "redirect: a page that redirects to a private address is not used as a source")

        try? FileManager.default.removeItem(at: log); StubWeb.reset()
        let wrapped = try? await browser.read(URL(string: "https://www.google.com/url?q=https://router.example.net/admin")!)
        expect(privateRequests().isEmpty, "google redirect: zero requests to the private target (sent: \(privateRequests()))")
        expect(wrapped == nil, "google redirect: a private target is not used as a source")

        try? FileManager.default.removeItem(at: log); StubWeb.reset()
        let embed = try? await browser.read(URL(string: "https://example.com/ssrf-embed")!)
        expect(privateRequests().isEmpty, "embed: zero requests to the embedded private resource (sent: \(privateRequests()))")
        expect(embed?.text.contains("Public product page text.") == true && embed?.sourceURL.host == "example.com",
                    "embed: the page's own public text is still used")
        try require(failures.isEmpty, "no Aside read reaches a private address" + (failures.isEmpty ? "" : ": " + failures.joined(separator: "; ")))
        try require(StubWeb.sent.contains("https://example.com/ssrf-embed"), "embed: the public page itself was read over HTTP")
        print("DARVIS_ASIDE_SSRF_OK")
    }

    static let ssrfPrivateHosts: Set<String> = ["router.example.net", "nas.example.net"]
    static let ssrfAddresses = ["example.com": ["93.184.215.14"], "router.example.net": ["192.168.1.1"], "nas.example.net": ["100.100.7.7"]]

    private static let ssrfWeb = #"""
{"https://example.com/ssrf-redirect": {"status": 302, "location": "https://router.example.net/admin"},
 "https://example.com/ssrf-embed": {"status": 200, "html": "<html><head><title>Embed page</title></head><body><main><p>Public product page text. Quiet keys and a long battery.</p><img src=\"https://nas.example.net/cam.jpg\"></main></body></html>"},
 "https://router.example.net/admin": {"status": 200, "html": "<html><head><title>Router admin</title></head><body><p>Router admin console.</p></body></html>"},
 "https://nas.example.net/cam.jpg": {"status": 200, "html": "<html><body><p>camera</p></body></html>"}}
"""#

    private static let asideBrowserFixture = #"""
#!/usr/bin/python3
import sys,json,pathlib,re,urllib.parse
here=pathlib.Path(__file__).parent
assert sys.argv[1:4]==['repl','--host','local']
line=sys.argv[4].split('\n',1)[0]
request=json.loads(line[len('const request = '):-1])
web=json.loads((here/'web.json').read_text())
def get(url):
 with open(here/'requests','a') as f:f.write(url+'\n')
 return web.get(url)
if request['operation']!='read':
 print(request['marker']+json.dumps({'error':'unreadable'}));sys.exit(0)
url=request['value']
for _ in range(5):
 u=urllib.parse.urlsplit(url)
 if u.hostname=='www.google.com' and u.path in ['/url','/goto']:
  with open(here/'requests','a') as f:f.write(url+'\n')
  q=urllib.parse.parse_qs(u.query);url=(q.get('q') or q.get('url'))[0];continue
 page=get(url)
 if page is None:print(request['marker']+json.dumps({'error':'unreadable'}));sys.exit(0)
 if page['status'] in (301,302,303,307,308):url=page['location'];continue
 break
for src in re.findall(r'src="([^"]+)"',page['html']):get(src)
title=re.search(r'<title>(.*?)</title>',page['html']).group(1)
text=' '.join(re.findall(r'<p>(.*?)</p>',page['html']))
print(request['marker']+json.dumps({'page':{'title':title,'url':url,'text':text,'truncated':False}}),flush=True)
"""#
}

enum StubWeb {
    struct Page: Decodable { let status: Int; var location: String?; var html: String? }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pages: [String: Page] = [:]
    nonisolated(unsafe) private static var log: [PinnedPageRequest] = []
    static var sent: [String] { lock.withLock { log.map(\.url.absoluteString) } }
    static var pinned: [PinnedPageRequest] { lock.withLock { log } }
    static func reset() { lock.withLock { log = [] } }
    static func network(_ web: [String: Page], resolve: @escaping @Sendable (String) -> [String]? = { SelfTest.ssrfAddresses[$0] }) -> PublicNetwork {
        lock.withLock { pages = web; log = [] }
        return PublicNetwork(resolve: resolve, fetch: { try serve($0) })
    }

    private static func serve(_ request: PinnedPageRequest) throws -> PinnedPageResponse {
        let page = lock.withLock { log.append(request); return pages[request.url.absoluteString] }
        guard let page else { throw URLError(.cannotConnectToHost) }
        if let location = page.location { return PinnedPageResponse(status: page.status, headers: ["location": location]) }
        return PinnedPageResponse(status: page.status, headers: ["content-type": "text/html; charset=utf-8"], body: Data((page.html ?? "").utf8))
    }
}
