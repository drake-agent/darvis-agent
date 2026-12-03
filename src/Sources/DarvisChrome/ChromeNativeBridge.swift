import Foundation
import CoreFoundation
import Darwin
#if os(macOS)
import AmbientContextKit
#endif

public final class ChromeNativeBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private struct PendingRequest {
        let id: UUID
        let signal: DispatchSemaphore
        var response: Data?
    }
    private var pending: PendingRequest?
    private var ambientWaiters: [UUID: CheckedContinuation<Data?, Never>] = [:]
    private let writeLock = NSLock()
    private var seen: [Data: Date] = [:]
    private let keyFolder: URL
    private let startedAt = Date()

    package static let operations: Set<String> = ["readCurrentTab", "snapshot", "click", "type", "agentStatus", "agentOpen",
                                                   "agentRead", "agentScroll", "agentMark", "agentNote", "agentRelease", "agentWindow", "agentShot", "agentFront",
                                                   "formList", "formFill", "formFocus", "formStatus", "prDiffLine"]

    public init(keyFolder: URL = ChromeBridgeKey.folder) { self.keyFolder = keyFolder }

    public func run(portName: String = ChromeTabReader.portName) throws {
        Darwin.signal(SIGPIPE, SIG_IGN)
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        var shouldFree: DarwinBoolean = false
        guard let port = CFMessagePortCreateLocal(nil, portName as CFString, { _, messageID, data, info in
            guard messageID == 1, let info, let data else { return nil }
            let bridge = Unmanaged<ChromeNativeBridge>.fromOpaque(info).takeUnretainedValue()
            guard let response = bridge.request(data as Data) else { return nil }
            return Unmanaged.passRetained(response as CFData)
        }, &context, &shouldFree), let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else {
            throw NSError(domain: "DarvisChrome", code: 1, userInfo: [NSLocalizedDescriptionKey: "Another Chrome connection is already open."])
        }
        defer { CFMessagePortInvalidate(port) }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        try write(Data(#"{"event":"ready"}"#.utf8))
        DispatchQueue.global(qos: .userInitiated).async { self.receive() }
        #if os(macOS)
        let ambient = ChromeAmbient.provider { [weak self] in await self?.askExtension() }
        if let ambient { Task { await Self.start(ambient, while: { [weak self] in self?.isStopped == false }) } }
        defer { ambient?.stop() }
        #endif
        Darwin.signal(SIGTERM, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        terminate.setEventHandler { [weak self] in self?.stop() }
        terminate.resume()
        defer { terminate.cancel() }
        while !isStopped {
            CFRunLoopRunInMode(.defaultMode, 0.25, true)
        }
    }

    #if os(macOS)
    private static func start(_ provider: AmbientProvider, while open: @escaping @Sendable () -> Bool) async {
        for attempt in 1...3 where open() && !provider.isRunning {
            let started = Task { try await provider.start(); return true }
            let watchdog = Task { try await Task.sleep(for: .seconds(3)); started.cancel(); provider.stop() }
            let ok = (try? await started.value) ?? false
            watchdog.cancel()
            if ok && provider.isRunning { return }
            provider.stop()
            FileHandle.standardError.write(Data("Darvis ACP helper did not start (try \(attempt)).\n".utf8))
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
    #endif

    func askExtension(timeout: TimeInterval = ChromeAmbient.askTimeout) async -> Data? {
        let id = UUID()
        let frame = Data(#"{"id":"\#(id.uuidString)","operation":"\#(ChromeAmbient.operation)"}"#.utf8)
        return await withCheckedContinuation { (done: CheckedContinuation<Data?, Never>) in
            lock.lock()
            guard !stopped else { lock.unlock(); done.resume(returning: nil); return }
            ambientWaiters[id] = done
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finishAmbient(id, nil) }
            do { try write(frame) } catch { finishAmbient(id, nil); stop() }
        }
    }

    private func finishAmbient(_ id: UUID, _ data: Data?) {
        lock.lock()
        let waiter = ambientWaiters.removeValue(forKey: id)
        lock.unlock()
        waiter?.resume(returning: data)
    }

    private func write(_ data: Data) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        try Self.writeFrame(data, to: .standardOutput)
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func request(_ message: Data) -> Data? {
        let now = Date()
        guard message.count <= ChromeBridgeKey.requestLimit, let key = ChromeBridgeKey.load(from: keyFolder),
              let opened = key.openRequest(message, now: now), opened.sent >= startedAt.addingTimeInterval(-0.5),
              opened.body.count <= 16000, remember(opened.tag, sent: opened.sent, now: now) else { return nil }
        let data = opened.body
        guard let request = try? JSONDecoder().decode(ChromeTabReadRequest.self, from: data),
              Self.operations.contains(request.operation) else { return nil }
        let semaphore = DispatchSemaphore(value: 0)
        lock.lock()
        guard !stopped else { lock.unlock(); return nil }
        pending = PendingRequest(id: request.id, signal: semaphore)
        lock.unlock()
        do { try write(data) }
        catch { stop() }
        _ = semaphore.wait(timeout: .now() + 8)
        lock.lock()
        let result = pending?.response
        pending = nil
        lock.unlock()
        return result.flatMap { try? key.sealReply($0, to: opened.tag) }
    }

    private func remember(_ tag: Data, sent: Date, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        seen = seen.filter { now.timeIntervalSince($0.value) <= ChromeBridgeKey.window }
        return seen.updateValue(sent, forKey: tag) == nil
    }

    private func receive() {
        defer { stop() }
        do {
            while let data = try Self.readFrame(from: .standardInput) {
                guard let reply = try? JSONDecoder().decode(ChromeTabReply.self, from: data) else { continue }
                lock.lock()
                if ambientWaiters[reply.id] != nil {
                    lock.unlock()
                    finishAmbient(reply.id, data)
                    continue
                }
                if reply.id == pending?.id, pending?.response == nil {
                    pending?.response = data
                    pending?.signal.signal()
                }
                lock.unlock()
            }
        } catch {}
    }

    private func stop() {
        lock.lock()
        stopped = true; pending?.signal.signal()
        let waiters = ambientWaiters.values
        ambientWaiters = [:]
        lock.unlock()
        waiters.forEach { $0.resume(returning: nil) }
    }

    public static func readFrame(from file: FileHandle) throws -> Data? {
        guard let header = try readExactly(4, from: file) else { return nil }
        let count = header.enumerated().reduce(UInt32(0)) { $0 | (UInt32($1.element) << UInt32($1.offset * 8)) }
        guard count > 0, count <= 256_000, let body = try readExactly(Int(count), from: file) else {
            throw NSError(domain: "DarvisChrome", code: 2)
        }
        return body
    }

    private static func readExactly(_ count: Int, from file: FileHandle) throws -> Data? {
        var result = Data()
        while result.count < count {
            guard let part = try file.read(upToCount: count - result.count), !part.isEmpty else {
                if result.isEmpty { return nil }
                throw NSError(domain: "DarvisChrome", code: 3)
            }
            result.append(part)
        }
        return result
    }

    public static func writeFrame(_ data: Data, to file: FileHandle) throws {
        guard !data.isEmpty, data.count <= 256_000 else { throw NSError(domain: "DarvisChrome", code: 4) }
        var count = UInt32(data.count).littleEndian
        var frame = withUnsafeBytes(of: &count) { Data($0) }
        frame.append(data)
        try file.write(contentsOf: frame)
    }
}
