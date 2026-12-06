import Foundation
import DarvisCore

extension HostClient {
    package func setACPWorkers(_ list: @escaping @Sendable () -> [ACPWorker]) { acpWorkerList = list }

    public func acpWorkers() -> [ACPWorker] { acpWorkerList() }

    func acpRefusal(_ pin: ACPWorkerPin?) -> String? {
        guard let pin else { return "어느 일꾼인지 확인하지 못했어요." } // copy:prompt
        let list = acpWorkerList()
        guard let worker = list.first(where: { $0.id == pin.id }), worker.name == pin.name else {
            return "\(pin.name) 일꾼이 설정에 없어요. 일꾼 이름을 확인하고 다시 부르세요." // copy:prompt
        }
        guard worker.digest == pin.digest else { return "\(pin.name) 일꾼 설정이 확인 카드 뒤에 바뀌었어요. 다시 부르세요." } // copy:prompt
        return ACPWorker.refusal(worker, others: list.filter { $0.id != worker.id })
    }

    package static func acpExecutable(_ worker: ACPWorker, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> URL? {
        let manager = FileManager.default
        if worker.executable.hasPrefix("/") {
            return manager.isExecutableFile(atPath: worker.executable) ? URL(fileURLWithPath: worker.executable) : nil
        }
        guard !worker.executable.contains("/"), !worker.executable.isEmpty else { return nil }
        let folders = (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        for folder in folders {
            let candidate = URL(fileURLWithPath: folder).appendingPathComponent(worker.executable)
            if manager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return AgentExecutables.installed(worker.executable)
    }

    func acpProvider(_ record: TaskRecord) -> ProviderRun? {
        guard let pin = record.acpWorker, let worker = acpWorkerList().first(where: { $0.id == pin.id }),
              let executable = Self.acpExecutable(worker) else { return nil }
        return ProviderRun(executablePath: executable.resolvingSymlinksInPath().path)
    }

    func submitACP(_ request: TaskRequest) async throws -> TaskRecord {
        guard request.dispatchedBy != nil, request.parentTaskID == nil, request.agentConversation != true, request.reviewOf == nil,
              request.workPlanStep == nil, (request.attachments ?? []).isEmpty, request.browserAction == nil, request.pageURL == nil,
              request.appControl == nil, let pin = request.acpWorker, request.target == pin.name,
              let draft = request.codexPrompt, draft.text == request.prompt else { throw DarvisError.invalidRequest }
        guard request.agentMode == nil || AgentMode(rawValue: request.agentMode!) != nil else { throw DarvisError.invalidRequest }
        try draft.validate()
        try validateProject(request.projectPath, kind: .acp)
        if let reason = acpRefusal(pin) { throw DarvisError.unsupported(reason) }
        let record = try await store.submit(Self.withoutEditedSecret(request))
        guard record.status == .queued, !submitted.contains(record.id) else { return record }
        submitted.insert(record.id)
        scheduleExecution(record)
        return record
    }

    func startACP(_ record: TaskRecord) async throws {
        let mode = record.agentMode ?? .build
        if let reason = acpRefusal(record.acpWorker) { throw DarvisError.unsupported(reason) }
        guard let pin = record.acpWorker, let worker = acpWorkerList().first(where: { $0.id == pin.id }) else { throw DarvisError.invalidRequest }
        guard let executable = Self.acpExecutable(worker) else {
            throw DarvisError.unsupported("\(worker.name) 실행 파일을 찾지 못했어요. 설치하거나 설정 → ACP 일꾼에서 경로를 고쳐 주세요.") // copy:prompt
        }
        let overrides = try ACPWorkerKeys.environment(for: worker, key: worker.keyVariable == nil ? .none : ACPWorkerKeys.read(worker.id))
        var prompt = try await checkedAgentPrompt(for: record)
        let directory = try await codingDirectory(record)
        try refuseWhileRestoring(directory)
        var launch = (executable: executable, arguments: worker.arguments)
        var folder = directory
        var copy: ACPReadOnlyCopy?
        let isRemoteACP = RemoteAgentConfig.target(for: executable, expected: .antigravity) != nil
        if mode.isReadOnly && !isRemoteACP {
            guard let wrapped = ACPSandbox.wrap(executable: executable, arguments: worker.arguments,
                                                denying: ACPSandbox.protectedFolders(project: directory)) else {
                throw DarvisError.unsupported(ACPSandbox.missing)
            }
            let made = try await Task.detached { try ACPReadOnlyCopy.make(project: directory) }.value
            copy = made
            launch = wrapped
            folder = made.work
            prompt = (mode.instruction(for: .acp).map { $0 + "\n" } ?? "") + ACPWorker.readOnlyNotice + "\n\n" + prompt
        } else if mode.isReadOnly {
            prompt = (mode.instruction(for: .acp).map { $0 + "\n" } ?? "") + ACPWorker.readOnlyNotice + "\n\n" + prompt
        } else {
            try await recordBuildStart(record, directory: directory)
        }
        prompt = AgentOutcome.instruction + "\n\n" + prompt
        await beginInstructionWatch(record, directory: directory)
        let session = ACPSession(executable: launch.executable, arguments: launch.arguments,
                                 environment: SealedEnvironment.acp(overrides: overrides), project: folder,
                                 prompt: prompt, worker: worker.name, model: worker.model, authMethod: worker.authMethod, readOnly: mode.isReadOnly, approvalWindow: claudeApprovalWindow,
                                 logDirectory: logDirectory) { [weak self, copy] event in
            guard let self else {
                switch event { case .completed, .failed, .cancelled: copy?.remove(); default: break }
                return
            }
            await self.handleACP(event, record: record, copy: copy)
        }
        await session.setWorker(workerTag(record))
        withRunning(record.id) { $0.acp = session }
        guard let current = await store.get(record.id), current.generation == record.generation, !current.status.isTerminal,
              current.status != .cancelling else {
            await session.cancel(); finishInstructionWatch(record.id); return
        }
        if let note = current.steerNotes?.first(where: \.isWaiting) { _ = await session.hold(note) }
        await session.start()
    }

    func holdACPNote(_ id: UUID) async {
        guard let session = running[id]?.acp, let record = await store.get(id),
              let note = record.steerNotes?.first(where: \.isWaiting) else { return }
        _ = await session.hold(note)
    }

    private static func isCancelled(_ event: ACPEvent) -> Bool { if case .cancelled = event { true } else { false } }

    func handleACP(_ event: ACPEvent, record: TaskRecord, copy readOnlyCopy: ACPReadOnlyCopy? = nil) async {
        migrationCallbacks += 1
        defer { migrationCallbacks -= 1 }
        let terminal: Bool
        switch event { case .completed, .failed, .cancelled: terminal = true; default: terminal = false }
        if terminal, migrationDraining, let session = running[record.id]?.acp, !(await session.processExited()) {
            persistenceFaults[record.id] = Self.migrationExitUnconfirmed
        }
        let copy = terminal ? readOnlyCopy : nil
        defer { copy?.remove() }
        defer {
            if terminal {
                endAgentSession(record.id)
                migrationCallbacks += 1
                Task {
                    await self.deliverSteerAfter()
                    await self.migrationCallbackFinished()
                }
            }
        }
        guard let current = await store.get(record.id), !current.status.isTerminal else { return }
        let name = record.acpWorker?.name ?? record.target
        var changed: String?
        if let copy {
            let paths = await Task.detached { copy.changes() }.value
            if !paths.isEmpty { changed = ACPReadOnlyCopy.changedLine(worker: name, paths: paths) }
            if let failure = await Task.detached(operation: { copy.remove() }).value {
                ProcessLog(directory: logDirectory, name: "acp")
                    .append("task \(record.id): read-only copy not removed, left at \(copy.holder.path): \(failure)")
            }
        }
        do {
            if let changed, !Self.isCancelled(event) {
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .failed, error: changed,
                                                    plan: livePlans[record.id], narration: liveNarrations[record.id])
                return
            }
            switch event {
            case .started(let session):
                _ = try await store.update(record.id, generation: record.generation, status: .running,
                                           progress: "\(name) 작업 시작", threadID: session, provider: Self.accepted(current.provider, model: nil))
            case .text:
                guard current.pendingApproval == nil else { return }
                let writing = "\(name) 답변 작성 중"
                if current.status == .running, current.progress == writing {
                    withRunning(record.id) { $0.unpersistedTextTime = Date() }
                } else {
                    _ = try await store.update(record.id, generation: record.generation, status: .running, progress: writing)
                }
                notifyChanged()
            case .activity(let text):
                withRunning(record.id) { $0.activity = text }
                if current.status == .running && current.progress != text {
                    _ = try await store.update(record.id, generation: record.generation, status: .running, progress: text)
                }
                notifyChanged()
            case .step(let step):
                appendStep(step, to: record.id, logs: false)
                notifyChanged()
            case .stepFinished(let callID, let failed):
                finishStep(callID, failed: failed, in: record.id)
                notifyChanged()
            case .plan(let plan): setPlan(plan, for: record.id)
            case .models(let names): if let id = record.acpWorker?.id { ACPWorkerModels.remember(names, for: id) }
            case .narration(let sentence): setNarration(sentence, for: record.id)
            case .needsApproval(let approval):
                let gate = AppLaunchGate(trace: record.id)
                withRunning(record.id) { $0.approvalGate = (approval.id, gate) }
                do { try await store.awaitApproval(record.id, generation: record.generation, approval: approval) }
                catch DarvisError.invalidTransition {
                    guard let session = running[record.id]?.acp else { dropGate(\.approvalGate, for: record.id, ifStill: approval.id); return }
                    try await denyUnshown(approval, record: record, gate: gate) { try await session.decideApproval($0, gate: $1) }
                }
            case .approvalResolved(let approvalID):
                _ = dropGate(\.approvalGate, for: record.id, ifStill: approvalID)?.cancel()
                try await store.resolveApproval(record.id, approvalID: approvalID)
            case .noteSent(let noteID):
                if try await store.markSteerAfterSentInSession(record.id, noteID: noteID) { steerAfterWaiting.remove(record.id) }
                _ = try await store.update(record.id, generation: record.generation, status: .running, progress: SteerNote.afterDoneSentInSession)
                notifyChanged()
            case .completed(let raw):
                let (text, outcome) = Self.readOutcome(raw, record: record)
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .completed, result: text, plan: livePlans[record.id],
                                                    narration: liveNarrations[record.id], outcome: outcome)
            case .cancelled:
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .cancelled, plan: livePlans[record.id],
                                                    narration: liveNarrations[record.id])
            case .failed(let message):
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .failed, error: message,
                                                    plan: livePlans[record.id], narration: liveNarrations[record.id])
            }
        } catch DarvisError.staleGeneration { }
        catch DarvisError.approvalLapsed { }
        catch DarvisError.invalidTransition { }
        catch {
            persistenceFaults[record.id] = error.localizedDescription
            if let session = running[record.id]?.acp { await session.fail("작업 기록을 저장하지 못해 멈췄어요. 자동 재전송하지 않았습니다.") } // copy:prompt
        }
    }
}
