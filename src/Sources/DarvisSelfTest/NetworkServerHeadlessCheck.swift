import Foundation
import Darwin
import DarvisCore

extension SelfTest {
    static func networkServerHeadlessCheck() throws {
        setbuf(stdout, nil)
        do { try networkServerHeadlessRun(port: try freeLoopbackPortPair()) }
        catch is HeadlessHelperDidNotStart {
            print("RETRY: network server ended before its first NETWORK_READY; trying a new free port pair")
            do { try networkServerHeadlessRun(port: try freeLoopbackPortPair()) }
            catch is HeadlessHelperDidNotStart { throw CheckError.failed("network server ended before NETWORK_READY") }
        }
        print("DARVIS_NETWORK_SERVER_HEADLESS_OK")
    }

    private struct HeadlessHelperDidNotStart: Error {}

    private static func networkServerHeadlessRun(port: UInt16) throws {
        let endpoint = try PairingEndpoint.generate(host: "127.0.0.1", port: port, name: "Darvis Headless Check")
        let line = String(decoding: try JSONEncoder().encode(endpoint), as: UTF8.self)
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--network-server"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        let watch = ChildProcess.ExitWatch(process)
        try process.run()
        defer { ChildProcess.stop(process) }
        let deadline = DispatchTime.now() + 60
        var buffer = Data()
        var readySeen = false

        func send(_ command: String) throws {
            guard ChildProcess.writeAll(input.fileHandleForWriting, Data((command + "\n").utf8), until: deadline) else {
                throw CheckError.failed("network server took no `\(command.hasPrefix("{") ? "endpoint" : command)` line")
            }
        }
        func expect(_ status: String) throws {
            while true {
                if let newline = buffer.firstIndex(of: 0x0A) {
                    let text = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                    buffer = Data(buffer[(newline + 1)...])
                    guard text == "NETWORK_READY" || text == "NETWORK_OFFLINE" else { continue }
                    try require(text == status, "network server says \(status) (got \(text))")
                    readySeen = readySeen || text == "NETWORK_READY"
                    return
                }
                switch ChildProcess.readSome(output.fileHandleForReading, until: deadline) {
                case .data(let chunk): buffer.append(chunk)
                case .end:
                    if !readySeen { throw HeadlessHelperDidNotStart() }
                    throw CheckError.failed("network server ended before \(status)")
                case .gaveUp: throw CheckError.failed("network server sent no \(status) in 60 s")
                }
            }
        }

        try send(line)
        try expect("NETWORK_READY")
        try send("stop")
        try expect("NETWORK_OFFLINE")
        try send("start")
        try expect("NETWORK_READY")
        try send("finish")
        try? input.fileHandleForWriting.close()
        try require(watch.wait(until: deadline), "network server exits after finish")
        try require(process.terminationStatus == 0, "network server exits 0 (status \(process.terminationStatus))")
    }
}
