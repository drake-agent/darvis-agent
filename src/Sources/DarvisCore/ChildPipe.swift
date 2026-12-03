import Foundation
import Darwin

package enum ChildPipe {
    package static func ignoreSigpipe(_ handle: FileHandle) throws {
        guard fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw DarvisError.invalidRequest }
    }

    package static func write(_ handle: FileHandle, _ data: Data) throws {
        try ignoreSigpipe(handle)
        do { try handle.write(contentsOf: data) }
        catch {
            if isBrokenPipe(error) { throw DarvisError.transport("하위 프로세스 입력 끊김") }
            throw error
        }
    }

    package static func isBrokenPipe(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EPIPE) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EPIPE) { return true }
        return false
    }
}

package final class ChildPipeWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "darvis.child-pipe-writer", qos: .userInitiated)

    package init(_ handle: FileHandle) { self.handle = handle }

    package func send(_ data: Data, onError: @escaping @Sendable (Error) -> Void) {
        let handle = self.handle
        queue.async {
            do { try ChildPipe.write(handle, data) } catch { onError(error) }
        }
    }

    package func close() {
        let handle = self.handle
        queue.async { try? handle.close() }
    }
}
