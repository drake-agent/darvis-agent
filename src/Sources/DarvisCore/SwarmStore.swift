import Foundation
import CryptoKit
import Darwin

public struct SwarmJobIdentity: Codable, Equatable, Sendable {
    public let namespace: UUID
    public let job: UUID
    public init(namespace: UUID, job: UUID) { self.namespace = namespace; self.job = job }
}

public struct SwarmArtifact: Codable, Equatable, Sendable {
    public let namespace: UUID
    public let job: UUID
    public let id: UUID
    public let digest: String
    public let bytes: Int
}

public enum SwarmReceipt: String, Codable, Sendable {
    case accepted, dispatching, bound, completed, failed, cancelled, interrupted
}

@MainActor
public final class SwarmStore {
    public struct Entry: Codable, Equatable, Sendable {
        public var job: CallJob
        public var identity: SwarmJobIdentity
        public var messageID: UUID
        public var receipt: SwarmReceipt
        public var input: SwarmArtifact
        public var output: SwarmArtifact?
        public var steering: SwarmArtifact?
    }

    struct Manifest: Codable, Sendable {
        var version = 2
        var namespace: UUID
        var migrated = false
        var spokenHighWater = 0
        var legacyResearchContext: UUID?
        var catalog: BotCatalog?
        var jobs: [Entry] = []
        var history: [Entry] = []
        var research = SwarmAgent(id: .research)
        var coding = SwarmAgent(id: .coding)
    }

    private struct Envelope: Codable {
        let payload: Data
        let digest: String
    }

    package struct MigrationArchive: Sendable {
        package let manifestData: Data
        package let sourceSHA256: String
        package let namespace: UUID
        package let artifacts: [UUID: Data]
        package var entries: [Entry] { manifest.jobs + manifest.history }
        fileprivate let manifest: Manifest
        package static let byteLimit = 64 * 1024 * 1024

        package init(manifestData: Data, namespace: UUID, artifacts: [UUID: Data]) throws {
            guard manifestData.count <= Self.byteLimit,
                  artifacts.values.reduce(manifestData.count, { $0 + $1.count }) <= Self.byteLimit else { throw Failure.quota }
            let envelope = try JSONDecoder().decode(Envelope.self, from: manifestData)
            guard SwarmStore.hash(envelope.payload) == envelope.digest else { throw Failure.corrupt }
            let manifest = try JSONDecoder().decode(Manifest.self, from: envelope.payload)
            guard manifest.version == 2, manifest.namespace == namespace else { throw Failure.foreignReference }
            try manifest.catalog?.validate()
            var references: [UUID: SwarmArtifact] = [:]
            try SwarmStore.validate(manifest, namespace: namespace) { reference, identity in
                guard reference.namespace == namespace, identity.namespace == namespace,
                      reference.job == identity.job else { throw Failure.foreignReference }
                if let old = references[reference.id], old != reference { throw Failure.corrupt }
                references[reference.id] = reference
                guard let bytes = artifacts[reference.id], bytes.count == reference.bytes,
                      SwarmStore.hash(bytes) == reference.digest,
                      let text = String(data: bytes, encoding: .utf8) else { throw Failure.corrupt }
                return text
            }
            guard Set(references.keys) == Set(artifacts.keys) else { throw Failure.corrupt }
            self.manifest = manifest
            self.manifestData = manifestData
            self.sourceSHA256 = SwarmStore.hash(manifestData)
            self.namespace = namespace
            self.artifacts = artifacts
        }
    }

    package func migrationArchive() throws -> MigrationArchive {
        try requireOpen()
        guard let data = try Self.readOptional(root, "manifest.json", limit: quota) else { throw Failure.corrupt }
        var files: [UUID: Data] = [:]
        var total = data.count
        for entry in manifest.jobs + manifest.history {
            for reference in [entry.input, entry.output, entry.steering].compactMap({ $0 }) where files[reference.id] == nil {
                guard let bytes = try Self.readOptional(artifacts, reference.id.uuidString, limit: quota) else { throw Failure.corrupt }
                total += bytes.count
                guard total <= MigrationArchive.byteLimit else { throw Failure.quota }
                files[reference.id] = bytes
            }
        }
        let snapshot = try MigrationArchive(manifestData: data, namespace: namespace, artifacts: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard try encoder.encode(snapshot.manifest) == encoder.encode(manifest) else { throw Failure.corrupt }
        return snapshot
    }

    package func withMigrationArchive<T: Sendable>(
        _ operation: @MainActor (MigrationArchive) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        let archive = try migrationArchive()
        guard archive.entries.allSatisfy({ entry in
            [.completed, .failed, .cancelled].contains(entry.receipt) && !entry.job.interrupted
                && (entry.job.codingRun == nil || entry.job.codingRun?.phase == .settled)
        }) else { throw MigrationPreparationFailure.busy }
        migrationFrozen = true
        defer { migrationFrozen = false }
        let result = try await operation(archive)
        try Task.checkCancellation()
        let current = try migrationArchive()
        guard current.manifestData == archive.manifestData, current.artifacts == archive.artifacts else {
            throw MigrationPreparationFailure.sourceChanged
        }
        return result
    }

    public enum Failure: Error { case unsafeFile, corrupt, foreignReference, quota, locked, write }
    package enum WritePoint { case artifact, manifest, directorySync, cleanup, migration, reclamation, reclaimed }
    package var beforeWrite: ((WritePoint) throws -> Void)?
    package enum CommitResult { case committed, degraded }
    public let namespace: UUID
    public let directory: URL
    public let quota: Int
    private let root: Int32
    private let artifacts: Int32
    private let lock: Int32
    private var ownsDescriptors = false
    public private(set) var isClosed = false
    private var manifest: Manifest
    private var artifactBytes = 0
    private var manifestBytes = 0
    private var migrationFrozen = false
    public static let retainedTerminalJobs = 32
    public static let retainedTerminalOpenings = 8
    public var entries: [Entry] { manifest.jobs }
    public var migrationComplete: Bool { manifest.migrated }
    var nextNumber: Int { manifest.spokenHighWater + 1 }
    var research: SwarmAgent { manifest.research }
    var coding: SwarmAgent { manifest.coding }
    public var botCatalog: BotCatalog { manifest.catalog ?? BotCatalog() }

    func saveBotCatalog(_ catalog: BotCatalog) throws -> CommitResult {
        try requireOpen()
        try catalog.validate()
        var next = manifest
        next.catalog = catalog
        return try commit(next)
    }

    public init(directory support: URL, quota: Int = 32 * 1024 * 1024) throws {
        self.quota = quota
        directory = support.appendingPathComponent("swarm-v2", isDirectory: true)
        guard support.resolvingSymlinksInPath().standardizedFileURL == support.standardizedFileURL else { throw Failure.unsafeFile }
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw Failure.write }
        root = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw Failure.unsafeFile }
        do { try Self.check(root, directory: true) } catch { close(root); throw error }
        lock = openat(root, "lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { close(root); throw Failure.unsafeFile }
        do { try Self.check(lock, directory: false) } catch { close(lock); close(root); throw error }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { close(lock); close(root); throw Failure.locked }
        if mkdirat(root, "artifacts", 0o700) != 0 && errno != EEXIST {
            close(lock); close(root); throw Failure.write
        }
        artifacts = openat(root, "artifacts", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard artifacts >= 0 else { close(lock); close(root); throw Failure.unsafeFile }
        do {
            try Self.check(artifacts, directory: true)
            let identity: UUID
            if let bytes = try Self.readOptional(root, "namespace", limit: 100) {
                guard let string = String(data: bytes, encoding: .utf8), let parsed = UUID(uuidString: string) else { throw Failure.corrupt }
                identity = parsed
            } else {
                guard try Self.readOptional(root, "manifest.json", limit: quota) == nil,
                      try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("artifacts").path).isEmpty else { throw Failure.corrupt }
                identity = UUID()
                try Self.create(root, "namespace", Data(identity.uuidString.utf8))
            }
            namespace = identity
            if let bytes = try Self.readOptional(root, "manifest.json", limit: quota) {
                let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
                guard Self.hash(envelope.payload) == envelope.digest else { throw Failure.corrupt }
                manifest = try JSONDecoder().decode(Manifest.self, from: envelope.payload)
                guard manifest.version == 2, manifest.namespace == identity else { throw Failure.foreignReference }
                try manifest.catalog?.validate()
            } else {
                guard try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("artifacts").path).isEmpty else { throw Failure.corrupt }
                manifest = Manifest(namespace: identity)
            }
        } catch { close(artifacts); close(lock); close(root); throw error }
        ownsDescriptors = true
        try validate()
        manifestBytes = try Self.readOptional(root, "manifest.json", limit: quota)?.count ?? 0
        try removeUncommittedFiles()
        if try Self.readOptional(root, "manifest.json", limit: quota) == nil {
            guard try commit(manifest) == .committed else { throw Failure.write }
        }
        do { _ = try reclaim(protecting: [], pressure: false) }
        catch Failure.write { }
        catch Failure.quota { }
    }

    deinit {
        guard !isClosed else { return }
        if ownsDescriptors { close(artifacts); close(lock); close(root) }
    }

    public func release() {
        guard !isClosed, ownsDescriptors else { return }
        isClosed = true
        if ownsDescriptors { close(artifacts); close(lock); close(root) }
    }

    private func requireOpen() throws {
        if isClosed { throw Failure.write }
    }

    public func read(_ reference: SwarmArtifact, for identity: SwarmJobIdentity) throws -> String {
        try requireOpen()
        guard identity.namespace == namespace, reference.namespace == namespace, reference.job == identity.job else { throw Failure.foreignReference }
        guard reference.bytes >= 0, reference.bytes <= quota,
              let bytes = try artifactData(reference.id),
              bytes.count == reference.bytes, Self.hash(bytes) == reference.digest,
              let value = String(data: bytes, encoding: .utf8) else { throw Failure.corrupt }
        return value
    }

    private func artifactData(_ id: UUID) throws -> Data? {
        return try Self.readOptional(artifacts, id.uuidString, limit: quota)
    }

    private func validate() throws {
        try Self.validate(manifest, namespace: namespace) { try self.read($0, for: $1) }
    }

    private nonisolated static func validate(_ manifest: Manifest, namespace: UUID,
                                             read: (SwarmArtifact, SwarmJobIdentity) throws -> String) throws {
        guard manifest.spokenHighWater >= 0, manifest.spokenHighWater < Int.max else { throw Failure.corrupt }
        var ids = Set<UUID>(), numbers = Set<String>(), messages = Set<UUID>()
        for entry in manifest.jobs {
            guard entry.identity.namespace == namespace, entry.identity.job == entry.job.durableID,
                  ids.insert(entry.identity.job).inserted, numbers.insert(entry.job.id).inserted,
                  messages.insert(entry.messageID).inserted, let number = Int(entry.job.id), number > 0, number <= manifest.spokenHighWater,
                  entry.messageID == entry.job.openingID else { throw Failure.corrupt }
            _ = try read(entry.input, entry.identity)
            if let output = entry.output { _ = try read(output, entry.identity) }
            if let steering = entry.steering { _ = try read(steering, entry.identity) }
        }
        for entry in manifest.history {
            guard entry.identity.namespace == namespace, entry.identity.job == entry.job.durableID,
                  messages.insert(entry.messageID).inserted, entry.messageID == entry.job.openingID else { throw Failure.corrupt }
            _ = try read(entry.input, entry.identity)
            if let output = entry.output { _ = try read(output, entry.identity) }
            if let steering = entry.steering { _ = try read(steering, entry.identity) }
        }
        let all = manifest.jobs + manifest.history
        for entry in all {
            guard entry.job.detailArtifact == entry.output else { throw Failure.corrupt }
            let valid: Bool
            switch entry.receipt {
            case .accepted: valid = (entry.job.state == .queued || entry.job.state == .running) && entry.job.taskID == nil && !entry.job.interrupted
            case .dispatching: valid = entry.job.state == .running && !entry.job.interrupted
            case .bound: valid = (entry.job.state == .running || entry.job.state == .needsApproval)
                && ((entry.job.taskID != nil && entry.job.requestID != nil) || entry.job.codingRun != nil) && !entry.job.interrupted
            case .completed: valid = entry.job.state == .done && !entry.job.interrupted
            case .failed: valid = entry.job.state == .failed && !entry.job.interrupted
            case .cancelled: valid = entry.job.state == .cancelled && !entry.job.interrupted
            case .interrupted: valid = entry.job.state == .failed && entry.job.interrupted
            }
            guard valid else { throw Failure.corrupt }
            if let run = entry.job.codingRun {
                guard run.belongs(to: entry.job, namespace: namespace, retainingSettledOpening: true) else { throw Failure.corrupt }
            }
        }
        for agent in [manifest.research, manifest.coding] {
            if let reference = agent.contextArtifact {
                guard all.contains(where: { $0.identity.job == reference.job && $0.output == reference && $0.receipt == .completed && SwarmSpecialist(lane: $0.job.lane) == agent.id }) else { throw Failure.foreignReference }
                _ = try read(reference, SwarmJobIdentity(namespace: namespace, job: reference.job))
            }
        }
        guard manifest.research.id == .research, manifest.coding.id == .coding, manifest.coding.contextTaskID == nil else { throw Failure.corrupt }
        if let task = manifest.research.contextTaskID, manifest.migrated,
           !all.contains(where: { $0.job.taskID == task && $0.receipt == .completed && $0.job.lane == .research }) {
            guard manifest.legacyResearchContext == task else { throw Failure.foreignReference }
        }
    }

    private func artifact(_ text: String, job: UUID) throws -> SwarmArtifact {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        try beforeWrite?(.artifact)
        let bytes = Data(SecretText.scrub(text).utf8)
        try budget(adding: bytes.count)
        let reference = SwarmArtifact(namespace: namespace, job: job, id: UUID(), digest: Self.hash(bytes), bytes: bytes.count)
        artifactBytes += bytes.count
        try Self.create(artifacts, reference.id.uuidString, bytes)
        return reference
    }

    package func stopReplay(of id: UUID) throws -> CommitResult {
        try requireOpen()
        guard let index = manifest.jobs.firstIndex(where: { $0.identity.job == id && $0.receipt == .accepted }) else { return .committed }
        var next = manifest
        next.jobs[index].receipt = .interrupted
        next.jobs[index].job.state = .failed
        next.jobs[index].job.interrupted = true
        next.jobs[index].job.summary = Self.interruptedNotice
        return try commit(next, stoppingReplay: true)
    }

    package func save(_ jobs: [CallJob], research: SwarmAgent, coding: SwarmAgent, dispatching: UUID? = nil) throws -> CommitResult {
        try requireOpen()
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        let old = Dictionary(uniqueKeysWithValues: manifest.jobs.map { ($0.identity.job, $0) })
        let protected = Set(jobs.filter {
            $0.state.isActive || $0.interrupted || old[$0.durableID]?.messageID != $0.openingID
                || old[$0.durableID]?.job.state != $0.state
                || old[$0.durableID]?.job.interrupted != $0.interrupted
                || old[$0.durableID]?.job.resultDelivered != $0.resultDelivered
        }.map(\.durableID))
        let delivering = (try? candidate(jobs, research: research, coding: coding, dispatching: dispatching,
                                         artifact: { _, _ in throw Failure.write })).map(deliveryOnly) ?? false
        var removed = delivering ? [] : try reclaim(protecting: protected, pressure: false)
        do {
            return try saveOnce(jobs.filter { !removed.contains($0.durableID) }, research: research, coding: coding, dispatching: dispatching, protecting: protected)
        } catch Failure.quota {
            try removeUncommittedFiles()
            let historyCount = manifest.history.count
            let extra = try reclaim(protecting: protected, pressure: true)
            guard !extra.isEmpty || manifest.history.count < historyCount else { throw Failure.quota }
            removed.formUnion(extra)
            return try saveOnce(jobs.filter { !removed.contains($0.durableID) }, research: research, coding: coding, dispatching: dispatching, protecting: protected)
        }
    }

    private func saveOnce(_ jobs: [CallJob], research: SwarmAgent, coding: SwarmAgent, dispatching: UUID?, protecting: Set<UUID>) throws -> CommitResult {
        var created = false
        var next = try candidate(jobs, research: research, coding: coding, dispatching: dispatching) {
            created = true
            return try self.artifact($0, job: $1)
        }
        let delivering = !created && deliveryOnly(next)
        next = retaining(next, protecting: protecting, pressure: false)
        guard try commit(next, delivering: delivering) == .committed else { return .degraded }
        do {
            try beforeWrite?(.cleanup)
            try removeUncommittedFiles()
            return .committed
        } catch { return .degraded }
    }

    private func candidate(_ jobs: [CallJob], research: SwarmAgent, coding: SwarmAgent, dispatching: UUID?,
                           artifact: (String, UUID) throws -> SwarmArtifact) throws -> Manifest {
        var next = manifest
        let previous = Dictionary(uniqueKeysWithValues: manifest.jobs.map { ($0.identity.job, $0) })
        next.spokenHighWater = max(next.spokenHighWater, jobs.compactMap { Int($0.id) }.max() ?? 0)
        next.research = research
        next.coding = coding
        next.jobs = try jobs.map { job in
            let old = previous[job.durableID]
            let sameOpening = old?.messageID == job.openingID
            if !sameOpening, let old, old.receipt != .accepted { next.history.append(old) }
            let input: SwarmArtifact
            if sameOpening, let old { input = old.input }
            else { input = try artifact(job.steerText ?? job.text, job.durableID) }
            var steering = sameOpening ? old?.steering : nil
            if sameOpening, let text = job.steerText, let old {
                if let previous = steering, try read(previous, for: old.identity) == SecretText.scrub(text) {
                    steering = previous
                } else {
                    steering = try artifact(text, job.durableID)
                }
            }
            var output = sameOpening ? old?.output : nil
            if job.state == .done, output == nil, let result = job.result {
                output = try artifact(result, job.durableID)
            }
            let receipt: SwarmReceipt
            if job.interrupted { receipt = .interrupted }
            else if job.state == .done { receipt = .completed }
            else if job.state == .failed { receipt = .failed }
            else if job.state == .cancelled { receipt = .cancelled }
            else if dispatching == job.openingID { receipt = .dispatching }
            else if job.taskID != nil || job.codingRun != nil { receipt = .bound }
            else { receipt = sameOpening ? (old?.receipt ?? .accepted) : .accepted }
            var stored = job
            stored.text = ""
            stored.steerText = nil
            stored.result = nil
            stored.summary = job.result.map { CallJobSummary.prefix(SecretText.scrub($0)) } ?? job.summary.map(SecretText.scrub)
            stored.kind = SecretText.scrub(job.kind)
            stored.detailArtifact = output
            return Entry(job: stored, identity: SwarmJobIdentity(namespace: namespace, job: job.durableID),
                         messageID: job.openingID, receipt: receipt, input: input, output: output, steering: steering)
        }
        for entry in next.jobs where entry.receipt == .completed {
            if next.research.lastCompletedJobID == entry.job.id, entry.job.lane == .research { next.research.contextArtifact = entry.output }
            if next.coding.lastCompletedJobID == entry.job.id, entry.job.lane == .coding { next.coding.contextArtifact = entry.output }
        }
        return next
    }

    private func deliveryOnly(_ next: Manifest) -> Bool {
        guard next.research == manifest.research, next.coding == manifest.coding, next.history == manifest.history,
              next.spokenHighWater == manifest.spokenHighWater else { return false }
        let previous = Dictionary(uniqueKeysWithValues: manifest.jobs.map { ($0.identity.job, $0) })
        var heard = false
        for entry in next.jobs {
            guard let old = previous[entry.identity.job], old.messageID == entry.messageID else { return false }
            var same = entry
            if !old.job.resultDelivered && entry.job.resultDelivered {
                same.job.resultDelivered = false
                heard = true
            }
            guard same == old || same == Self.recovered(old) else { return false }
        }
        return heard
    }

    private static func recovered(_ entry: Entry) -> Entry {
        var entry = entry
        if entry.receipt == .accepted {
            entry.job.state = .queued
        } else if entry.receipt == .dispatching || entry.receipt == .bound {
            entry.receipt = .interrupted
            entry.job.state = .failed
            entry.job.interrupted = true
            entry.job.summary = interruptedNotice
        }
        return entry
    }

    private func retaining(_ source: Manifest, protecting: Set<UUID>, pressure: Bool) -> Manifest {
        var next = source
        let contexts = [source.research.contextArtifact, source.coding.contextArtifact].compactMap { $0 }
        let ownsResearchTask: (Entry) -> Bool = {
            $0.receipt == .completed && $0.job.lane == .research && $0.job.taskID != nil
                && $0.job.taskID == source.research.contextTaskID
        }
        let researchOwner = (source.jobs.last(where: ownsResearchTask) ?? source.history.last(where: ownsResearchTask))?.messageID
        func pinned(_ entry: Entry, current: Bool) -> Bool {
            if current && protecting.contains(entry.identity.job) { return true }
            if ![SwarmReceipt.completed, .failed, .cancelled].contains(entry.receipt) { return true }
            if current && (entry.job.state == .done || entry.job.state == .failed) && !entry.job.resultDelivered { return true }
            if let output = entry.output, contexts.contains(output) { return true }
            return entry.messageID == researchOwner
        }
        var remaining = pressure ? 0 : quota / 4
        func keep(_ entries: [Entry], limit: Int, current: Bool) -> [Entry] {
            var count = 0
            let kept = entries.reversed().filter { entry in
                if !current && entry.receipt == .accepted { return false }
                if pinned(entry, current: current) { return true }
                let bytes = entry.input.bytes + (entry.output?.bytes ?? 0) + (entry.steering?.bytes ?? 0)
                guard !pressure, count < limit, bytes <= remaining else { return false }
                count += 1
                remaining -= bytes
                return true
            }
            return kept.reversed()
        }
        next.jobs = keep(source.jobs, limit: Self.retainedTerminalJobs, current: true)
        next.history = keep(source.history, limit: Self.retainedTerminalOpenings, current: false)
        return next
    }

    @discardableResult
    private func reclaim(protecting: Set<UUID>, pressure: Bool) throws -> Set<UUID> {
        try requireOpen()
        let next = retaining(manifest, protecting: protecting, pressure: pressure)
        guard next.jobs.count != manifest.jobs.count || next.history.count != manifest.history.count else { return [] }
        let removed = Set(manifest.jobs.map { $0.identity.job }).subtracting(next.jobs.map { $0.identity.job })
        try beforeWrite?(.reclamation)
        guard try commit(next, reclaiming: true) == .committed else { throw Failure.write }
        try beforeWrite?(.reclaimed)
        try removeUncommittedFiles()
        return removed
    }

    public func migrate(_ rows: [CallJobCheckpoint]) throws {
        try requireOpen()
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        guard !manifest.migrated else { return }
        guard manifest.jobs.isEmpty else { throw Failure.corrupt }
        var next = manifest
        for row in rows {
            guard let number = Int(row.id), number > 0, number < Int.max else { throw Failure.corrupt }
            next.spokenHighWater = max(next.spokenHighWater, number)
            if row.lane == .research, row.state == .done, let parent = row.parentTaskID {
                next.legacyResearchContext = parent
                next.research.contextTaskID = parent
            }
        }
        for row in CallJobJournal.replay(rows) {
            guard let number = Int(row.id), number > 0 else { throw Failure.corrupt }
            var job = CallJob(id: row.id, state: .failed, kind: SecretText.scrub(row.kind), text: "", usesScreen: row.usesScreen,
                              steerable: true, lane: row.lane, summary: row.migrationIssue.map(SecretText.scrub) ?? Self.interruptedNotice)
            job.interrupted = true
            job.legacyParentTaskID = row.parentTaskID
            if row.lane == .research, let parent = row.parentTaskID {
                next.legacyResearchContext = parent
                next.research.contextTaskID = parent
            }
            let input = try artifact(row.text, job: job.durableID)
            next.jobs.append(Entry(job: job, identity: SwarmJobIdentity(namespace: namespace, job: job.durableID),
                                   messageID: job.openingID, receipt: .interrupted, input: input))
        }
        next.migrated = true
        try beforeWrite?(.migration)
        guard try commit(next) == .committed else { throw Failure.write }
    }

    public static let interruptedNotice = "앱이 종료되어 결과를 확인하지 못했어요. 다시 보내기 전에 기존 작업을 확인해 주세요."

    package func recover() throws -> [CallJob] {
        try requireOpen()
        return try manifest.jobs.map { entry in
            var job = entry.job
            job.text = try read(entry.input, for: entry.identity)
            job.steerText = try entry.steering.map { try read($0, for: entry.identity) }
            job.result = try entry.output.map { try read($0, for: entry.identity) }
            job.detailArtifact = entry.output
            if entry.receipt == .accepted {
                job.state = .queued
            } else if entry.receipt == .dispatching || entry.receipt == .bound {
                job.state = .failed
                job.interrupted = true
                job.summary = Self.interruptedNotice
            }
            return job
        }
    }

    private func commit(_ next: Manifest, reclaiming: Bool = false, stoppingReplay: Bool = false, delivering: Bool = false) throws -> CommitResult {
        try requireOpen()
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        let payload = try JSONEncoder().encode(next)
        let bytes = try JSONEncoder().encode(Envelope(payload: payload, digest: Self.hash(payload)))
        if stoppingReplay {
            guard bytes.count <= quota, manifestBytes <= quota, artifactBytes <= quota,
                  artifactBytes - (quota - manifestBytes) <= quota - bytes.count else { throw Failure.quota }
        } else if reclaiming {
            guard bytes.count <= manifestBytes, artifactBytes <= quota - manifestBytes else { throw Failure.quota }
        } else if delivering {
            guard bytes.count <= quota, artifactBytes <= quota - bytes.count else { throw Failure.quota }
        } else {
            try budget(adding: bytes.count)
        }
        try beforeWrite?(.manifest)
        let temporary = "manifest-\(UUID().uuidString).tmp"
        defer { unlinkat(root, temporary, 0) }
        try Self.create(root, temporary, bytes)
        guard renameat(root, temporary, root, "manifest.json") == 0 else { throw Failure.write } // pattern-ok:
        manifest = next
        manifestBytes = bytes.count
        do {
            try beforeWrite?(.directorySync)
            guard fsync(root) == 0 else { throw Failure.write }
            return .committed
        } catch { return .degraded }
    }

    private func removeUncommittedFiles() throws {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        let referenced = Set((manifest.jobs + manifest.history).flatMap { entry in
            [entry.input.id] + (entry.output.map { [$0.id] } ?? []) + (entry.steering.map { [$0.id] } ?? [])
        })
        var total = 0
        var removed = false
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("artifacts").path) {
            guard let id = UUID(uuidString: name) else { throw Failure.unsafeFile }
            let fd = openat(artifacts, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw Failure.unsafeFile }
            defer { close(fd) }
            try Self.check(fd, directory: false)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_size >= 0, info.st_size <= quota else { throw Failure.quota }
            if referenced.contains(id) {
                guard total <= quota - Int(info.st_size) else { throw Failure.quota }
                total += Int(info.st_size)
            } else {
                guard unlinkat(artifacts, name, 0) == 0 else { throw Failure.write }
                removed = true
            }
        }
        artifactBytes = total
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            guard name.hasPrefix("manifest-"), name.hasSuffix(".tmp"), UUID(uuidString: String(name.dropFirst(9).dropLast(4))) != nil else { continue }
            _ = try Self.readOptional(root, name, limit: quota)
            guard unlinkat(root, name, 0) == 0 else { throw Failure.write }
            removed = true
        }
        if removed { guard fsync(artifacts) == 0, fsync(root) == 0 else { throw Failure.write } }
    }

    private func budget(adding count: Int) throws {
        guard count >= 0, manifestBytes <= quota, artifactBytes <= quota - manifestBytes,
              count <= quota - manifestBytes - artifactBytes else { throw Failure.quota }
    }

    private nonisolated static func hash(_ bytes: Data) -> String { bytes.sha256Hex }

    private static func check(_ fd: Int32, directory: Bool) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG), directory || info.st_nlink == 1 else { throw Failure.unsafeFile }
    }

    private static func readOptional(_ folder: Int32, _ name: String, limit: Int) throws -> Data? {
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 { if errno == ENOENT { return nil }; throw Failure.unsafeFile }
        defer { close(fd) }
        try check(fd, directory: false)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size <= limit else { throw Failure.quota }
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count == 0 { break }
            guard count > 0 else { throw Failure.corrupt }
            bytes.append(contentsOf: buffer.prefix(count))
            guard bytes.count <= limit else { throw Failure.quota }
        }
        return bytes
    }

    private static func create(_ folder: Int32, _ name: String, _ bytes: Data) throws {
        let fd = PrivateFile.create(name, in: folder)
        guard fd >= 0 else { throw Failure.write }
        defer { close(fd) }
        guard PrivateFile.writeAll(bytes, to: fd) else { throw Failure.write }
        guard fsync(fd) == 0, fsync(folder) == 0 else { throw Failure.write }
    }
}
