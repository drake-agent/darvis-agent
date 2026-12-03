import Foundation
import DarvisCore

@MainActor
public final class SystemVoiceGenerator: HostVoiceGenerating {
    private var child: SayChild?
    private var poll: Task<Void, Never>?
    private var file: URL?

    private let executable: URL
    private let leadingArguments: [String]

    public convenience init() { self.init(executable: URL(fileURLWithPath: "/usr/bin/say"), leadingArguments: []) }

    package init(executable: URL, leadingArguments: [String]) {
        self.executable = executable
        self.leadingArguments = leadingArguments
    }

    public func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                         completion: @escaping (Result<Void, Error>) -> Void) {
        cancel()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-voice-\(UUID().uuidString).wav")
        let child: SayChild
        do {
            child = SayChild(try ProcessGroup.spawn(executable: executable,
                arguments: leadingArguments + ["-o", file.path, "--file-format=WAVE", "--data-format=LEI16@24000", "-f", "-"],
                environment: ProcessInfo.processInfo.environment, directory: FileManager.default.temporaryDirectory,
                failure: "say 실행 실패"))
        } catch { completion(.failure(error)); return }
        do { try child.send(Data(text.utf8)) } catch {
            child.stop()
            try? FileManager.default.removeItem(at: file)
            completion(.failure(error))
            return
        }
        self.child = child
        self.file = file
        poll = Task { @MainActor [weak self] in
            var emitted = 0
            let deadline = Deadline(seconds: 40)
            while !Task.isCancelled {
                let status = child.status
                if let data = try? Data(contentsOf: file), let start = Self.dataStart(data) {
                    let end = start + (data.count - start) / 2 * 2
                    if end > start + emitted {
                        onChunk(data.subdata(in: (start + emitted)..<end))
                        emitted = end - start
                    }
                }
                if let status {
                    guard let self, self.child === child else { return }
                    self.clear()
                    completion(emitted > 0 && status == 0 ? .success(()) : .failure(SystemVoiceFailure.render))
                    return
                }
                if deadline.expired {
                    guard let self, self.child === child else { return }
                    self.cancel()
                    completion(.failure(SystemVoiceFailure.render))
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    public func cancel() {
        poll?.cancel()
        clear()
    }

    private func clear() {
        poll = nil
        child?.stop()
        child = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }

    nonisolated public static func dataStart(_ data: Data) -> Int? {
        guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8) else { return nil }
        var offset = 12
        while offset + 8 <= data.count {
            let id = data.subdata(in: offset..<(offset + 4))
            let size = data.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            if id == Data("data".utf8) { return offset + 8 }
            offset += 8 + size + size % 2
        }
        return nil
    }
}

private enum SystemVoiceFailure: Error { case render }

private final class SayChild: @unchecked Sendable {
    private let pid: pid_t
    private let input: FileHandle
    private let outputs: [FileHandle]
    private let lock = NSLock()
    private var exit: Int32?
    private var stopped = false

    init(_ spawned: ProcessGroup.Spawned) {
        pid = spawned.pid
        input = FileHandle(fileDescriptor: spawned.stdin, closeOnDealloc: true)
        outputs = [spawned.stdout, spawned.stderr].map { FileHandle(fileDescriptor: $0, closeOnDealloc: true) }
        let pid = spawned.pid
        Task.detached { [weak self] in
            let status = await ProcessGroup.exitStatus(pid) ?? -1
            self?.lock.withLock { self?.exit = status }
        }
    }

    var status: Int32? { lock.withLock { exit } }

    func send(_ data: Data) throws {
        try ChildPipe.write(input, data)
        try? input.close()
    }

    func stop() {
        guard lock.withLock({ () -> Bool in defer { stopped = true }; return !stopped }) else { return }
        let pid = pid
        Task.detached { await ProcessGroup.stop(pid: pid) }
    }
}
