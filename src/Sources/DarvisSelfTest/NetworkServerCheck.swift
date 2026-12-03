import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func networkServerCheck() async throws {
        guard let line = readLine(), let endpoint = try? JSONDecoder().decode(PairingEndpoint.self, from: Data(line.utf8)),
              (try? endpoint.validate()) != nil, endpoint.port < UInt16.max else {
            FileHandle.standardError.write(Data(("darvis-selftest --network-server needs a pairing endpoint JSON line on stdin "
                + "(sent by scripts/check-iphone-simulator.py or --network-server-headless)\n").utf8))
            exit(2)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-network-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = HostClient(store: try TaskStore(directory: directory), codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        if let index = CommandLine.arguments.firstIndex(of: "--thoughts-base"), CommandLine.arguments.count > index + 1 {
            HostThoughts.bind(base: URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true))
        }
        defer { HostThoughts.bind(base: nil) }
        let listener = PairedListener()
        let localListener = PairedListener()
        let localEndpoint = try PairingEndpoint(host: "127.0.0.1", port: endpoint.port + 1, name: endpoint.name, identity: endpoint.identity, secret: endpoint.secret)
        let deadline = Task {
            try await Task.sleep(for: .seconds(240))
            await listener.stop()
            await localListener.stop()
            try? FileManager.default.removeItem(at: directory)
            exit(124)
        }
        defer { deadline.cancel() }
        func start() async throws {
            try await listener.start(endpoint: endpoint, bindHost: endpoint.host) { try await HostRPC.handle($0, client: host) }
            try await localListener.start(endpoint: localEndpoint, bindHost: localEndpoint.host) { try await HostRPC.handle($0, client: host) }
            FileHandle.standardOutput.write(Data("NETWORK_READY\n".utf8))
        }
        try await start()
        while let command = await Task.detached(operation: { readLine() }).value {
            switch command {
            case "stop":
                await listener.stop()
                await localListener.stop()
                FileHandle.standardOutput.write(Data("NETWORK_OFFLINE\n".utf8))
            case "start": try await start()
            case "finish": await listener.stop(); await localListener.stop(); return
            default: await listener.stop(); await localListener.stop(); throw DarvisError.invalidRequest
            }
        }
        await listener.stop()
        await localListener.stop()
    }
}
