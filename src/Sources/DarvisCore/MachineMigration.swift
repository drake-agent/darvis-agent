import Foundation

public enum MachineMigration {
    public static let doneKey = "darvis.machines.migrated"
    public static let foldersDoneKey = "darvis.machines.folders.migrated"

    public static let legacyMachines: [Machine] = []
    public static let legacyBoard: URL? = nil

    public static func isLegacyBoard(_ board: URL) -> Bool {
        guard let legacyBoard else { return false }
        return DasksRequests.origin(board) == DasksRequests.origin(legacyBoard)
    }

    static let legacyLocalModelID = "studio"

    static let legacyKeys = ["darvis.onboarding.completed", "darvis.model.conversation", "darvis.model.speech",
                             "darvis.dasks.answered", "darvis.project.selectedPath"]

    public enum Outcome: Equatable, Sendable { case alreadyDone, nothingToMove, seeded }

    @discardableResult
    public static func run(_ defaults: UserDefaults = .standard, guest: Bool = DarvisProfile.isGuest, usedBefore: Bool? = nil) -> Outcome {
        fillFolders(defaults, guest: guest)
        guard !defaults.bool(forKey: doneKey) else { return .alreadyDone }
        defer { defaults.set(true, forKey: doneKey) }
        let usedBefore = usedBefore ?? legacyKeys.contains { defaults.object(forKey: $0) != nil }
        guard !guest, usedBefore, !legacyMachines.isEmpty else { return .nothingToMove }
        if defaults.object(forKey: MachineRegistry.listKey) == nil {
            MachineRegistry.save(legacyMachines, to: defaults)
        }
        if defaults.object(forKey: DasksBoardClient.boardKey) == nil, let legacyBoard {
            defaults.set(legacyBoard.absoluteString, forKey: DasksBoardClient.boardKey)
        }
        if defaults.string(forKey: LocalModels.selectedKey) == legacyLocalModelID {
            defaults.set(LocalModels.remoteID, forKey: LocalModels.selectedKey)
        }
        return .seeded
    }

    @discardableResult
    public static func fillFolders(_ defaults: UserDefaults = .standard, guest: Bool = DarvisProfile.isGuest) -> Int {
        guard !guest, !defaults.bool(forKey: foldersDoneKey) else { return 0 }
        guard !MachineRegistry.unreadable(defaults) else { return 0 }
        guard let data = defaults.data(forKey: MachineRegistry.listKey) else {
            defaults.set(true, forKey: foldersDoneKey)
            return 0
        }
        guard var entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return 0 }
        var filled = 0
        for index in entries.indices {
            let entry = entries[index]
            guard entry["home"] == nil, entry["pythonBin"] == nil,
                  let id = entry["id"] as? String, let host = entry["sshHost"] as? String,
                  let legacy = legacyMachines.first(where: { $0.id == id && $0.sshHost == host }),
                  legacy.home != nil || legacy.pythonBin != nil else { continue }
            if let home = legacy.home { entries[index]["home"] = home }
            if let pythonBin = legacy.pythonBin { entries[index]["pythonBin"] = pythonBin }
            filled += 1
        }
        if filled > 0 {
            guard let next = try? JSONSerialization.data(withJSONObject: entries),
                  (try? JSONDecoder().decode([Machine].self, from: next)) != nil else { return 0 }
            defaults.set(next, forKey: MachineRegistry.listKey)
        }
        defaults.set(true, forKey: foldersDoneKey)
        return filled
    }
}
