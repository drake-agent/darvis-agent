import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func machineReachCheck() async throws {
        let cases: [(Int32, String, MachineReach.Result)] = [
            (0, "up\n", .ok),
            (255, "alex@studio: Permission denied (publickey,password,keyboard-interactive).\n", .needsKey),
            (255, "Received disconnect from 10.0.0.2 port 22:2: Too many authentication failures\n", .needsKey),
            (255, "No ED25519 host key is known for studio and you have requested strict checking.\nHost key verification failed.\n",
             .unknownHostKey),
            (255, "@@@@@@@@@@@\n@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\nHost key verification failed.\n", .changedHostKey),
            (255, "ssh: Could not resolve hostname nowhere: nodename nor servname provided, or not known\n", .unreachable),
            (255, "ssh: connect to host 10.0.0.9 port 22: Connection refused\n", .unreachable),
            (255, "ssh: connect to host 10.0.0.9 port 22: Operation timed out\n", .unreachable),
            (-1, "cancelled", .unreachable),
            (255, "", .unreachable),
            (1, "up\n", .failed("up")),
            (255, "kex_exchange_identification: read: Connection reset by peer\n", .failed("kex_exchange_identification: read: Connection reset by peer")),
        ]
        for (status, output, expected) in cases {
            try require(MachineReach.classify(status: status, output: output) == expected, "ssh answer \(status) → \(expected)")
        }

        try require(MachineReach.fixCommands(.needsKey, host: "me@studio", hasKey: true) == ["ssh-copy-id me@studio"], "key: copy only")
        try require(MachineReach.fixCommands(.needsKey, host: "studio", hasKey: false) == ["ssh-keygen -t ed25519", "ssh-copy-id studio"],
                    "no key: make one first")
        try require(MachineReach.fixCommands(.unknownHostKey, host: "studio", hasKey: true) == ["ssh studio"], "first connection: ssh once")
        for result in [MachineReach.Result.ok, .changedHostKey, .unreachable, .failed("x")] {
            try require(MachineReach.fixCommands(result, host: "studio", hasKey: false).isEmpty, "no command for \(result)")
        }

        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("darvis-machine-reach-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try require(!MachineReach.hasOwnKey(home: home), "empty ~/.ssh: no key")
        try Data().write(to: home.appendingPathComponent(".ssh/id_ed25519.pub"))
        try require(MachineReach.hasOwnKey(home: home), "id_ed25519.pub: key")

        let fake = home.appendingPathComponent("fake-ssh")
        let argsFile = home.appendingPathComponent("args")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(argsFile.path)'\necho 'me@box: Permission denied (publickey).' >&2\nexit 255\n".utf8)
            .write(to: fake)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let result = await MachineReach.check(host: "me@box", ssh: fake, timeout: 5)
        try require(result == .needsKey, "fake ssh: refused key read as needsKey (\(result))")
        let args = (try String(contentsOf: argsFile, encoding: .utf8)).split(separator: "\n").map(String.init)
        try require(args == ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=yes", "me@box", "echo up"],
                    "ssh call: BatchMode, 5 s, strict host key, host, echo up (\(args))")
        let bad = await MachineReach.check(host: "-oProxyCommand=x", ssh: fake, timeout: 5)
        try require(bad != .ok && bad != .needsKey, "an option-shaped host never reaches ssh")
        print("MACHINE_REACH_OK")
    }
}
