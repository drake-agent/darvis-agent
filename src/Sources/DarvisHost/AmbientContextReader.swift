#if os(macOS)
import Foundation
import Darwin
import DarvisCore

public struct AmbientContextReader: Sendable {
    public struct Reading: Sendable, Equatable {
        public let descriptor: AmbientDescriptor
        public let answer: AmbientAnswer
    }

    let folder: URL
    let timeout: TimeInterval
    static let helperLimit = 3
    static let helperScanLimit = 16

    public static var defaultFolder: URL {
        AmbientContextProtocol.folderComponents.reduce(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    public init(folder: URL = AmbientContextReader.defaultFolder, timeout: TimeInterval = 0.12) {
        self.folder = folder; self.timeout = timeout
    }

    public func read(bundleID: String, pid: Int32) async -> Reading? {
        guard !bundleID.isEmpty, pid > 0, Self.privateToUser(folder, directory: true) else { return nil }
        let own = folder.appendingPathComponent("\(bundleID).\(pid).json")
        if FileManager.default.fileExists(atPath: own.path) {
            guard let descriptor = Self.load(own), descriptor.forAppID == nil, descriptor.answers(forBundleID: bundleID, pid: pid),
                  Self.listens(pid: descriptor.listenerPID, on: descriptor.endpoint) else { return nil }
            return await ask(descriptor)
        }
        let prefix = "\(bundleID).\(pid).for."
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
        let helpers = names.sorted().prefix(Self.helperScanLimit).compactMap { name -> AmbientDescriptor? in
            let middle = name.dropFirst(prefix.count).dropLast(".json".count)
            guard let named = Int32(middle), let descriptor = Self.load(folder.appendingPathComponent(name)),
                  descriptor.pid == named, descriptor.answers(forBundleID: bundleID, pid: pid),
                  Self.parent(of: descriptor.pid) == pid, Self.listens(pid: descriptor.listenerPID, on: descriptor.endpoint) else { return nil }
            return descriptor
        }.prefix(Self.helperLimit)
        guard !helpers.isEmpty else { return nil }
        let readings = await withTaskGroup(of: (Int, Reading?).self) { group in
            for (index, helper) in helpers.enumerated() { group.addTask { (index, await ask(helper)) } }
            var all: [(Int, Reading?)] = []
            for await result in group { all.append(result) }
            return all.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        return readings.first { !$0.answer.focusPath.isEmpty } ?? readings.first
    }

    func ask(_ descriptor: AmbientDescriptor) async -> Reading? {
        var request = URLRequest(url: descriptor.endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        for (name, value) in Self.headers(token: descriptor.token) { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = Self.body
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let data = await Self.fetch(request, session: session), let answer = AmbientAnswer.parseReadResult(data),
              answer.instance == descriptor.instance, answer.protocolVersion == descriptor.protocolVersion else { return nil }
        return Reading(descriptor: descriptor, answer: answer)
    }

    static let answerLimit = 1_000_000

    static func fetch(_ request: URLRequest, session: URLSession) async -> Data? {
        guard let (bytes, response) = try? await session.bytes(for: request, delegate: NoRedirects()),
              let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == request.url,
              response.expectedContentLength <= Int64(answerLimit) else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > answerLimit { bytes.task.cancel(); return nil }
            }
        } catch { return nil }
        return data
    }

    public static func providerList(folder: URL = defaultFolder) -> [[String: Any]] {
        guard privateToUser(folder, directory: true) else { return [] }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        return names.prefix(50).map { name in
            let descriptor = load(folder.appendingPathComponent(name))
            var row: [String: Any] = ["file": name, "usable": descriptor != nil]
            if let descriptor {
                row["app"] = descriptor.appID; row["pid"] = Int(descriptor.pid); row["protocol"] = descriptor.protocolVersion
                if let forAppID = descriptor.forAppID { row["for"] = forAppID }
                row["listening"] = listens(pid: descriptor.listenerPID, on: descriptor.endpoint)
            }
            return row
        }
    }

    static func headers(token: String) -> [String: String] {
        ["Content-Type": "application/json", "Accept": "application/json, text/event-stream",
         "MCP-Protocol-Version": AmbientContextProtocol.mcpRevision, "Mcp-Method": "resources/read",
         "Mcp-Name": AmbientContextProtocol.currentURI, "Authorization": "Bearer \(token)"]
    }

    static let body: Data = {
        let object: [String: Any] = [
            "jsonrpc": "2.0", "id": AmbientAnswer.requestID, "method": "resources/read",
            "params": ["uri": AmbientContextProtocol.currentURI,
                       "_meta": ["io.modelcontextprotocol/protocolVersion": AmbientContextProtocol.mcpRevision,
                                 "io.modelcontextprotocol/clientCapabilities": [String: Any]()]]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }()

    static func load(_ url: URL) -> AmbientDescriptor? {
        guard privateToUser(url, directory: false) else { return nil }
        guard let handle = FileHandle(forReadingAtPath: url.path) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 16_385)) ?? Data()
        return AmbientDescriptor.parse(data)
    }

    static func privateToUser(_ url: URL, directory: Bool) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { return false }
        let kind = info.st_mode & S_IFMT
        return directory ? kind == S_IFDIR : kind == S_IFREG && info.st_size <= 16_384
    }

    static func parent(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }

    static func listens(pid: Int32, on endpoint: URL) -> Bool {
        guard let port = endpoint.port else { return false }
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return false }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 8)
        let used = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return false }
        let loopback = UInt32(0x7f00_0001).bigEndian
        for fd in fds.prefix(Int(used) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size,
                  socket.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let local = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            guard local == port, tcp.tcpsi_ini.insi_vflag & UInt8(INI_IPV4) != 0,
                  tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr == loopback else { continue }
            return true
        }
        return false
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
#endif
