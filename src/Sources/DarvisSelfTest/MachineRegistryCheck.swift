import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func machineRegistryCheck() async throws {
        func scratch() throws -> (UserDefaults, String) {
            let suite = "app.darvis.machine-registry-check.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("suite defaults") }
            return (defaults, suite)
        }

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            try require(MachineRegistry.load(defaults).isEmpty, "empty: no machines")
            try require(MachineRegistry.host(for: .localModel, defaults).isEmpty && MachineRegistry.host(for: .memoryServer, defaults).isEmpty,
                        "empty: every role's host is empty")
            try require(SSHRemote.machine(.localModel, defaults) == nil, "empty: no ssh remote")
            try require(LocalModels.all(defaults, guest: false).isEmpty, "empty: no machine DS4 in the local models")
            let services = EstateServices.make(guest: false, directory: FileManager.default.temporaryDirectory, machines: [])
            try require(services.proposer == nil && services.search == nil && services.hotSet == nil && services.work == nil && !services.hasStudio,
                        "empty: no estate services")
            let probe = await RemoteProbe.check(ssh: URL(fileURLWithPath: "/usr/bin/false"), timeout: 1, host: "")
            try require(probe == (false, false, false), "empty: the connection probe answers off at once")
            try require(DasksBoardClient.savedBoard(defaults) == DasksRequests.unsetBoard && !DasksBoardClient.isConfigured(defaults),
                        "empty: no board address = board off")
            let client = DasksBoardClient(board: DasksBoardClient.savedBoard(defaults), passphrases: .memory(),
                                          transport: { _ in throw CheckError.failed("a request left for an unset board") })
            do { _ = try await client.cards(); throw CheckError.failed("an unset board answered") }
            catch let error as DasksBoardError { try require(error == .badText(DasksRequests.unsetText), "empty: board refuses before any request") }
            try require(MachineMigration.run(defaults, guest: false) == .nothingToMove && MachineRegistry.load(defaults).isEmpty
                        && defaults.object(forKey: DasksBoardClient.boardKey) == nil, "a new install is not seeded")
        }

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            let box = Machine(id: "box", name: "Box", sshHost: "me@box.local", roles: [.localModel])
            let brain = Machine(id: "brain", name: "Brain", sshHost: "brain", roles: [.memoryServer])
            try require(MachineRegistry.upsert(box, in: defaults) && MachineRegistry.upsert(brain, in: defaults), "valid machines save")
            try require(MachineRegistry.load(defaults) == [box, brain], "round trip keeps order and fields")
            var renamed = box; renamed.name = "Box 2"
            MachineRegistry.upsert(renamed, in: defaults)
            try require(MachineRegistry.load(defaults).map(\.name) == ["Box 2", "Brain"], "same id replaces in place")
            try require(MachineRegistry.host(for: .localModel, defaults) == "me@box.local" && MachineRegistry.host(for: .memoryServer, defaults) == "brain",
                        "each role finds its machine")
            try require(SSHRemote.machine(.localModel, defaults)?.host == "me@box.local", "ssh remote comes from the list")
            try require(LocalModels.all(defaults, guest: false).first?.name == "Box 2 DS4", "the machine's DS4 is listed under its name")
            for bad in ["", "-oProxyCommand=sh", "a b", "host;rm", "h$(x)", "호스트", String(repeating: "a", count: 300)] {
                try require(!Machine.isValidHost(bad) && !MachineRegistry.upsert(Machine(name: "x", sshHost: bad, roles: []), in: defaults),
                            "host refused: \(bad.prefix(20))")
            }
            try require(!MachineRegistry.upsert(Machine(name: "  ", sshHost: "ok", roles: []), in: defaults), "a blank name is refused")
            let planted = [box, Machine(id: "evil", name: "Evil", sshHost: "-oProxyCommand=sh", roles: [.localModel]), box]
            defaults.set(try JSONEncoder().encode(planted), forKey: MachineRegistry.listKey)
            try require(MachineRegistry.load(defaults) == [box], "bad hosts and repeated ids are dropped on read")
            defaults.set(Data("not json".utf8), forKey: MachineRegistry.listKey)
            try require(MachineRegistry.load(defaults).isEmpty, "a broken stored list reads as empty")
            try require(!MachineRegistry.upsert(brain, in: defaults) && defaults.data(forKey: MachineRegistry.listKey) == Data("not json".utf8),
                        "a broken stored list is never overwritten by an edit")
            defaults.set(Data(#"[{"id":"old","name":"Old","sshHost":"old","roles":["agentRunner","localModel"]}]"#.utf8), forKey: MachineRegistry.listKey)
            try require(MachineRegistry.load(defaults) == [Machine(id: "old", name: "Old", sshHost: "old", roles: [.localModel])],
                        "an unknown role is skipped, the machine is kept")
            try require(MachineRegistry.upsert(brain, in: defaults)
                        && MachineRegistry.load(defaults) == [Machine(id: "old", name: "Old", sshHost: "old", roles: [.localModel]), brain],
                        "adding a computer after an unknown role keeps the old machine")
            MachineRegistry.save([box], to: defaults)
            MachineRegistry.remove("box", from: defaults)
            try require(MachineRegistry.load(defaults).isEmpty, "remove takes it out")
            let stored = String(decoding: try JSONEncoder().encode([box]), as: UTF8.self)
            try require(Set((try JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [[String: Any]])?.first?.keys.map { $0 } ?? [])
                        == ["id", "name", "sshHost", "roles"], "a stored machine has id, name, sshHost and roles only")
        }

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "darvis.onboarding.completed")
            try require(MachineMigration.legacyMachines.isEmpty && MachineMigration.legacyBoard == nil, "no machine or board is built in")
            try require(MachineMigration.run(defaults, guest: false) == .nothingToMove && MachineRegistry.load(defaults).isEmpty
                        && defaults.object(forKey: DasksBoardClient.boardKey) == nil, "nothing is seeded")
        }

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "darvis.onboarding.completed")
            let mine = Machine(id: "mine", name: "Mine", sshHost: "mine", roles: [])
            MachineRegistry.save([mine], to: defaults)
            defaults.set("http://board.test:4747", forKey: DasksBoardClient.boardKey)
            MachineMigration.run(defaults, guest: false)
            try require(MachineRegistry.load(defaults) == [mine], "an existing list is kept")
            try require(defaults.string(forKey: DasksBoardClient.boardKey) == "http://board.test:4747", "an existing board address is kept")
        }

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "darvis.onboarding.completed")
            try require(MachineMigration.run(defaults, guest: true) == .nothingToMove && MachineRegistry.load(defaults).isEmpty
                        && defaults.object(forKey: DasksBoardClient.boardKey) == nil, "a guest build is not seeded")
        }
        try machineFoldersCheck(scratch)
        try await machineReachCheck()
        print("DARVIS_MACHINE_REGISTRY_OK")
    }

    private static func machineFoldersCheck(_ scratch: () throws -> (UserDefaults, String)) throws {
        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(Data(#"[{"id":"studio","name":"Mac mini","sshHost":"studio","roles":["localModel"]},{"id":"eve","name":"eve","sshHost":"eve","roles":["memoryServer"]}]"#.utf8),
                         forKey: MachineRegistry.listKey)
            let old = MachineRegistry.load(defaults)
            try require(old.count == 2 && old.allSatisfy { $0.home == nil && $0.pythonBin == nil } && old[0].python == "python3",
                        "an older stored list reads with no folders: \(old)")
            try require(!MachineRegistry.unreadable(defaults), "an older stored list is readable")

            let box = Machine(id: "box", name: "Box", sshHost: "box", roles: [.localModel], home: "/Users/me", pythonBin: "/opt/venv/bin")
            MachineRegistry.save([box], to: defaults)
            try require(MachineRegistry.load(defaults) == [box] && box.python == "/opt/venv/bin/python", "folders round trip")
            try require(box.isThisMac(home: "/Users/me") && !box.isThisMac(home: "/Users/other")
                        && !Machine(name: "x", sshHost: "x", roles: []).isThisMac(home: "/Users/me"), "isThisMac compares the home folder")
            for bad in ["relative/bin", "/a b", "/a;rm", "/a/../b", "/$(x)", "/홈", "/a'b"] {
                try require(!Machine.isValidPath(bad), "folder refused: \(bad)")
                try require(!MachineRegistry.upsert(Machine(name: "x", sshHost: "x", roles: [], pythonBin: bad), in: defaults), "save refuses folder \(bad)")
            }
            defaults.set(Data(#"[{"id":"p","name":"P","sshHost":"p","roles":[],"home":"/a b","pythonBin":7}]"#.utf8), forKey: MachineRegistry.listKey)
            try require(MachineRegistry.load(defaults) == [Machine(id: "p", name: "P", sshHost: "p", roles: [])],
                        "a bad stored folder reads as nil and keeps the machine")
            let keys = Set((try JSONSerialization.jsonObject(with: try JSONEncoder().encode([box])) as? [[String: Any]])?.first?.keys.map { $0 } ?? [])
            try require(keys == ["id", "name", "sshHost", "roles", "home", "pythonBin"], "a stored machine has only names, hosts, roles and folders")
        }

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            let seededBefore = MachineMigration.legacyMachines.map { Machine(id: $0.id, name: $0.name, sshHost: $0.sshHost, roles: $0.roles) }
            let mine = Machine(id: "mine", name: "Mine", sshHost: "mine", roles: [.localModel])
            let renamedHost = Machine(id: "studio", name: "Studio", sshHost: "other-host", roles: [.localModel])
            MachineRegistry.save(seededBefore + [mine], to: defaults)
            defaults.set(true, forKey: MachineMigration.doneKey)
            try require(MachineMigration.run(defaults, guest: false) == .alreadyDone, "the seed itself does not run again")
            let filled = MachineRegistry.load(defaults)
            try require(filled == MachineMigration.legacyMachines + [mine], "the old machines get their folders, mine stays: \(filled)")
            MachineRegistry.save([renamedHost], to: defaults)
            try require(MachineMigration.fillFolders(defaults, guest: false) == 0 && MachineRegistry.load(defaults) == [renamedHost],
                        "runs once: a later list is never changed")

            let (other, otherSuite) = try scratch()
            defer { other.removePersistentDomain(forName: otherSuite) }
            MachineRegistry.save([renamedHost], to: other)
            try require(MachineMigration.fillFolders(other, guest: false) == 0 && MachineRegistry.load(other) == [renamedHost],
                        "a machine with the old id but another host is not filled")
            let (guest, guestSuite) = try scratch()
            defer { guest.removePersistentDomain(forName: guestSuite) }
            MachineRegistry.save(seededBefore, to: guest)
            try require(MachineMigration.fillFolders(guest, guest: true) == 0 && MachineRegistry.load(guest) == seededBefore,
                        "a guest build fills nothing")
            if let studio = MachineMigration.legacyMachines.first {
                let (kept, keptSuite) = try scratch()
                defer { kept.removePersistentDomain(forName: keptSuite) }
                kept.set(Data(#"[{"id":"\#(studio.id)","name":"Mac mini","sshHost":"\#(studio.sshHost)","roles":["agentRunner","localModel"]}]"#.utf8),
                         forKey: MachineRegistry.listKey)
                try require(MachineMigration.fillFolders(kept, guest: false) == 1, "the old Studio is filled")
                let raw = String(decoding: kept.data(forKey: MachineRegistry.listKey) ?? Data(), as: UTF8.self)
                try require(raw.contains("agentRunner") && MachineRegistry.load(kept).first?.pythonBin == studio.pythonBin,
                            "filling folders keeps a role another build wrote: \(raw)")
            }
            let (broken, brokenSuite) = try scratch()
            defer { broken.removePersistentDomain(forName: brokenSuite) }
            broken.set(Data("not json".utf8), forKey: MachineRegistry.listKey)
            try require(MachineMigration.fillFolders(broken, guest: false) == 0 && broken.data(forKey: MachineRegistry.listKey) == Data("not json".utf8)
                        && !broken.bool(forKey: MachineMigration.foldersDoneKey), "a broken list is left alone and tried again later")
        }

        let studio = Machine(id: "s", name: "Studio", sshHost: "s", roles: [.localModel])
        let brain = Machine(id: "b", name: "Brain", sshHost: "b", roles: [.memoryServer])
        try require(MachineRegistry.chipTitle([]) == "이 Mac" && MachineRegistry.chipTitle([brain]) == "Brain"
                    && MachineRegistry.chipTitle([brain, studio]) == "Studio +1", "the status chip names the machines")

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            try require(MachineRegistry.name(for: .localModel, defaults) == MachineRegistry.fallbackName
                        && ThoughtEngine.title(ThoughtEngine.whisper, defaults) == "\(MachineRegistry.fallbackName) Whisper",
                        "no machine: the neutral name")
            MachineRegistry.save([brain, Machine(id: "m", name: "Mac mini", sshHost: "m", roles: [.localModel])], to: defaults)
            try require(MachineRegistry.name(for: .localModel, defaults) == "Mac mini"
                        && ThoughtEngine.title(ThoughtEngine.whisper, defaults) == "Mac mini Whisper"
                        && ThoughtEngine.title(ThoughtEngine.mac, defaults) == ThoughtEngine.mac,
                        "the machine's own name")
            try require(ModelPreferences.Speech(rawValue: "studio") == .remote && ModelPreferences.Speech.remote.rawValue == "studio"
                        && ThoughtEngine.whisper == "Studio Whisper", "stored values keep their old spelling")
        }

        do {
            let (defaults, suite) = try scratch()
            defer { defaults.removePersistentDomain(forName: suite) }
            DarvisProfile.setGuestForTesting(true)
            defer { DarvisProfile.setGuestForTesting(nil) }
            let guestReady = AgentAvailability(codexInstalled: true, codexLoggedIn: true)
            defaults.set(ModelPreferences.Speech.remote.rawValue, forKey: ModelPreferences.speechKey)
            try require(DarvisProfile.hearsOnThisMacOnly(in: defaults)
                        && ModelPreferences(defaults: defaults, availability: guestReady, guest: true).speech == .mac,
                        "guest without a machine: this Mac only")
            MachineRegistry.save([studio], to: defaults)
            try require(!DarvisProfile.hearsOnThisMacOnly(in: defaults)
                        && ModelPreferences(defaults: defaults, availability: guestReady, guest: true).speech == .remote
                        && !ModelPreferences.hearsOneLanguage(guest: true, speech: "studio", defaults: defaults),
                        "guest with a machine: its Whisper when chosen")
            defaults.removeObject(forKey: ModelPreferences.speechKey)
            try require(ModelPreferences(defaults: defaults, availability: guestReady, guest: true).speech == .mac
                        && ModelPreferences.hearsOneLanguage(guest: true, speech: nil, defaults: defaults),
                        "guest with a machine, never chosen: this Mac")
            try require(DarvisProfile.blockedEstateCalls.isEmpty, "no estate gate call for the user's machine")
        }
    }
}
