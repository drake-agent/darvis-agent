import Foundation
import DarvisCore

public enum PhoneTaskFilter {
    public static func text(_ value: String) -> String {
        SecretText.Strict.trips(value) ? SecretText.Strict.hiddenLine : value
    }

    public static func text(_ value: String?) -> String? {
        guard let value else { return nil }
        return text(value)
    }

    public static func url(_ value: URL) -> URL {
        SecretText.Strict.trips(value.absoluteString) ? hiddenURL(scheme: value.scheme, host: value.host) : value
    }

    public static func url(_ value: String) -> String {
        guard SecretText.Strict.trips(value) else { return value }
        let parts = URLComponents(string: value)
        return hiddenURL(scheme: parts?.scheme, host: parts?.host).absoluteString
    }

    public static let placeholderURL = URL(string: "https://hidden.invalid")!

    private static func hiddenURL(scheme: String?, host: String?) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme?.lowercased()
        parts.host = host
        guard let scheme = parts.scheme, ["http", "https"].contains(scheme), let host, !host.isEmpty,
              let url = parts.url, !SecretText.Strict.trips(url.absoluteString) else { return placeholderURL }
        return url
    }

    public static func livePage(_ page: LivePage) -> LivePage {
        var copy = page.scrubbed { text($0) }
        copy.refreshError = text(page.refreshError)
        copy.saveNote = text(page.saveNote)
        return copy
    }

    public static func thought(_ record: ThoughtRecord) -> ThoughtRecord {
        var copy = record
        copy.transcript = text(record.transcript)
        copy.segmentTexts = record.segmentTexts.map { text($0) }
        copy.error = text(record.error)
        copy.recordingProblem = text(record.recordingProblem)
        copy.saveError = text(record.saveError)
        copy.organized = record.organized.map { organized in
            var organized = organized
            organized.echo = text(organized.echo)
            organized.memos = organized.memos.map { memo in
                var memo = memo
                memo.title = text(memo.title)
                memo.body = text(memo.body)
                return memo
            }
            organized.openQuestions = organized.openQuestions.map { text($0) }
            organized.nextActions = organized.nextActions.map { text($0) }
            organized.notes = organized.notes.map { text($0) }
            return organized
        }
        if spokenTrips(record) {
            copy.transcript = record.transcript.map { _ in SecretText.Strict.hiddenLine }
            copy.segmentTexts = record.segmentTexts.map { $0.map { _ in SecretText.Strict.hiddenLine } }
            copy.segmentWords = record.segmentWords?.map { $0.map { _ in [] } }
        }
        return copy
    }

    private static func spokenTrips(_ record: ThoughtRecord) -> Bool {
        let words = (record.segmentWords ?? []).flatMap { ($0 ?? []).map(\.text) }
        if SecretText.Strict.trips(record.transcript ?? "") { return true }
        if SecretText.Strict.trips(record.segmentTexts.compactMap { $0 }.joined(separator: "\n")) { return true }
        if SecretText.Strict.trips(words.joined(separator: " ")) { return true }
        return words.contains { SecretText.Strict.trips($0) }
    }

    public enum PhoneField: Sendable, Equatable {
        case filtered
        case passes
    }

    public static let recordFields: [(name: String, phone: PhoneField)] = [
        ("botReference", .passes),
        ("botContext", .filtered),
        ("resumable", .passes),
        ("id", .passes),
        ("requestID", .passes),
        ("kind", .passes),
        ("title", .filtered),
        ("prompt", .filtered),
        ("target", .filtered),
        ("projectPath", .filtered),
        ("status", .passes),
        ("messages", .filtered),
        ("progress", .filtered),
        ("result", .filtered),
        ("error", .filtered),
        ("createdAt", .passes),
        ("updatedAt", .passes),
        ("generation", .passes),
        ("threadID", .filtered),
        ("turnID", .filtered),
        ("parentTaskID", .passes),
        ("browserAction", .filtered),
        ("appControl", .filtered),
        ("pageURL", .filtered),
        ("page", .filtered),
        ("research", .filtered),
        ("pendingInput", .filtered),
        ("inputHistory", .filtered),
        ("recoveryCheckedAt", .passes),
        ("pendingApproval", .filtered),
        ("approvalHistory", .filtered),
        ("codexPrompt", .filtered),
        ("codexSummary", .filtered),
        ("mission", .filtered),
        ("workPlan", .filtered),
        ("agentConversation", .passes),
        ("agentMode", .passes),
        ("externalAgentSession", .filtered),
        ("forkedFrom", .filtered),
        ("answeredBy", .passes),
        ("activity", .filtered),
        ("steps", .filtered),
        ("stepSummary", .passes),
        ("agentPlan", .filtered),
        ("narration", .filtered),
        ("attachments", .filtered),
        ("brief", .filtered),
        ("conversationSteps", .filtered),
        ("conversationPlan", .filtered),
        ("steerNotes", .filtered),
        ("provider", .filtered),
        ("keepGoing", .filtered),
        ("agentOutcome", .passes),
        ("reviewOf", .passes),
        ("reviewDiffHash", .filtered),
        ("crossReview", .filtered),
        ("buildStart", .filtered),
        ("teamRun", .filtered),
        ("teamOf", .passes),
        ("restorePoint", .filtered),
        ("workReceipt", .filtered),
        ("stepLog", .filtered),
        ("outputs", .filtered),
        ("attention", .filtered),
        ("instructionChanges", .filtered),
        ("dispatchedBy", .filtered),
        ("fanIn", .passes),
        ("contextNotes", .filtered),
        ("workPlanStep", .passes),
        ("traceOf", .passes),
        ("codeTrace", .filtered),
        ("codingVariant", .passes),
        ("acpWorker", .filtered),
        ("canvasBox", .passes),
        ("compare", .filtered),
        ("compareOutcome", .filtered),
        ("canvasDiagram", .filtered),
        ("usageLimitResetAt", .passes),
        ("autoContinueCancelled", .passes),
        ("autoContinueFailure", .filtered),
        ("autoContinueStored", .passes),
        ("launchPending", .filtered),
    ]

    public static func record(_ record: TaskRecord) -> TaskRecord {
        var copy = record
        if let pageURL = record.pageURL, SecretText.Strict.trips(pageURL.absoluteString) { copy.pageURL = nil }
        copy.title = text(record.title)
        copy.prompt = text(record.prompt)
        copy.botContext = text(record.botContext)
        copy.target = text(record.target)
        copy.projectPath = text(record.projectPath)
        copy.threadID = text(record.threadID)
        copy.forkedFrom = text(record.forkedFrom)
        copy.turnID = text(record.turnID)
        copy.progress = text(record.progress)
        copy.result = text(AppPreview.stripped(record.result))
        copy.error = text(record.error)
        copy.autoContinueFailure = text(record.autoContinueFailure)
        copy.activity = text(record.activity)
        copy.narration = text(AppPreview.stripped(record.narration))
        copy.messages = record.messages.map { message in
            var message = message
            message.text = text(AppPreview.stripped(message.text))
            return message
        }
        copy.pendingApproval = record.pendingApproval.map(approval)
        copy.approvalHistory = record.approvalHistory?.map { exchange in
            var exchange = exchange
            exchange.approval = approval(exchange.approval)
            exchange.note = text(exchange.note)
            return exchange
        }
        copy.steerNotes = record.steerNotes?.map { note in
            var note = note
            note.text = text(note.text)
            note.failure = text(note.failure)
            return note
        }
        copy.pendingInput = record.pendingInput.map(input)
        copy.inputHistory = record.inputHistory?.map { exchange in
            var exchange = exchange
            exchange.question = input(exchange.question)
            var cleanAnswers: [String: String] = [:]
            for (rawKey, rawValue) in exchange.submission.answers {
                let cleanKey = text(rawKey)
                let cleanValue = text(rawValue)
                if cleanAnswers[cleanKey] == nil {
                    cleanAnswers[cleanKey] = cleanValue
                } else {
                    cleanAnswers["\(cleanKey)-\(cleanAnswers.count)"] = cleanValue
                }
            }
            exchange.submission.answers = cleanAnswers
            return exchange
        }
        copy.page = record.page.map(page)
        copy.research = record.research.map(research)
        copy.codexPrompt = record.codexPrompt.map(codexPrompt)
        copy.codexSummary = record.codexSummary.map { summary in
            var summary = summary
            summary.text = text(summary.text)
            summary.note = text(summary.note)
            summary.model = text(summary.model)
            return summary
        }
        copy.agentPlan = record.agentPlan?.map { item in
            var item = item
            item.text = text(item.text)
            return item
        }
        copy.steps = record.steps?.map { step in
            var step = step
            step.tool = text(step.tool)
            step.detail = text(step.detail)
            return step
        }
        copy.instructionChanges = nil
        copy.dispatchedBy = nil
        copy.codeTrace = nil
        copy.acpWorker = nil
        copy.compare = nil
        copy.compareOutcome = nil
        copy.canvasDiagram = nil
        copy.contextNotes = nil
        copy.reviewDiffHash = nil
        copy.crossReview?.reason = nil
        copy.crossReview?.diffHash = nil
        copy.buildStart = nil
        copy.teamRun = record.teamRun.map { TeamRunState(attack: $0.attack, fix: $0.fix, recheck: $0.recheck, updatedAt: $0.updatedAt) }
        copy.restorePoint = nil
        copy.launchPending = nil
        copy.workReceipt = record.workReceipt.map { WorkReceipt(count: $0.count, added: $0.added, removed: $0.removed) }
        copy.stepLog = nil
        copy.outputs = nil
        copy.attention = record.attention.map { AttentionVerdict(kind: $0.kind) }
        copy.conversationSteps = record.conversationSteps?.map { step in
            var step = step
            step.target = text(step.target)
            step.result = text(step.result)
            return step
        }
        copy.conversationPlan = record.conversationPlan.map { plan in
            var plan = plan
            plan.title = text(plan.title)
            plan.steps = plan.steps.map { item in
                var item = item
                item.text = text(item.text)
                return item
            }
            return plan
        }
        copy.brief = record.brief.map { brief in
            var brief = brief
            brief.text = text(brief.text)
            brief.original = text(brief.original)
            return brief
        }
        copy.attachments = record.attachments?.map { attachment in
            var attachment = attachment
            attachment.path = text(attachment.path)
            attachment.text = text(attachment.text)
            return attachment
        }
        copy.mission = record.mission.map(mission)
        copy.workPlan = record.workPlan.map(workPlan)
        if var action = record.browserAction {
            action.value = text(action.value)
            copy.browserAction = action
        }
        if var control = record.appControl {
            control.payload = text(control.payload)
            copy.appControl = control
        }
        if let session = record.externalAgentSession {
            copy.externalAgentSession = AgentSession(kind: session.kind, threadID: text(session.threadID), title: text(session.title),
                                                     directory: text(session.directory), updatedAt: session.updatedAt,
                                                     unavailableReason: text(session.unavailableReason))
        }
        if var mark = record.keepGoing {
            mark.failure = text(mark.failure)
            copy.keepGoing = mark
        }
        if var run = record.provider {
            run.executablePath = text(run.executablePath)
            run.model = text(run.model)
            copy.provider = run
        }
        return copy
    }

    public static func reply(_ reply: HostReply) -> HostReply {
        switch reply {
        case .codexPrompt(let draft): return .codexPrompt(draft.map(codexPrompt))
        case .workPlan(let value): return .workPlan(plan(value))
        case .info(let value): return .info(info(value))
        case .failure(let message): return .failure(text(message))
        case .usage(let snapshot): return .usage(usage(snapshot))
        case .agentInbox(let view): return .agentInbox(agentInbox(view))
        case .todayEvents(let value): return .todayEvents(todayEvents(value))
        case .task, .tasks, .taskSnapshot, .taskDelta: return reply
        case .page, .pages: return reply
        case .speech: return reply
        case .acknowledged: return reply
        case .decisionAway: return reply
        case .addressee: return reply
        case .taskDetail(let detail): return .taskDetail(taskDetail(detail))
        case .prMerge(.refused(let reason)): return .prMerge(.refused(text(reason)))
        case .prMerge: return reply
        case .ciRerun(.refused(let reason)): return .ciRerun(.refused(text(reason)))
        case .ciRerun: return reply
        case .macStatus: return reply
        case .thoughts, .thoughtPart: return reply
        case .missionShot: return reply
        case .courierAsks: return reply
        }
    }

    public static func taskDetail(_ detail: TaskDetail) -> TaskDetail {
        var stub = TaskRecord(kind: .codex, title: "", prompt: "", target: "")
        stub.steps = detail.steps
        stub.agentPlan = detail.agentPlan
        let shown = record(stub)
        var copy = detail
        copy.steps = shown.steps ?? []
        copy.agentPlan = shown.agentPlan
        copy.prs = detail.prs.map { pr in
            var pr = pr
            pr.repo = text(pr.repo)
            pr.title = text(pr.title)
            pr.url = pr.url.map { url($0) }
            pr.headSHA = text(pr.headSHA)
            pr.mergeBlock = text(pr.mergeBlock)
            pr.review = text(pr.review)
            pr.lanes = pr.lanes?.map { lane in
                var lane = lane
                lane.modes = lane.modes.map { text($0) }
                return lane
            }
            pr.files = pr.files.map { file in
                var file = file
                file.path = text(file.path)
                return file
            }
            return pr
        }
        return copy
    }

    private static func agentInbox(_ view: AgentInbox.PhoneView) -> AgentInbox.PhoneView {
        var copy = view
        let compatibleWaiting = view.waiting.filter { $0.agent != .agy }
        let droppedWaiting = view.waiting.count - compatibleWaiting.count
        copy.total = max(compatibleWaiting.count, view.total - droppedWaiting)
        copy.waiting = compatibleWaiting.map { session in
            var session = session
            session.sessionID = text(session.sessionID)
            session.cwd = text(session.cwd)
            session.message = text(session.message)
            if var report = session.report {
                report.summary = text(report.summary)
                report.files = report.files.map(text)
                report.taskID = report.taskID.map(text)
                report.runID = report.runID.map(text)
                session.report = report
            }
            return session
        }
        copy.asks = view.asks.filter { $0.agent != .agy }.map { ask in
            var ask = ask
            ask.sessionID = text(ask.sessionID)
            ask.tool = text(ask.tool)
            ask.cwd = text(ask.cwd)
            ask.input = nil
            ask.detail = ask.macOnly == true ? (ask.fullView == true ? AgentInbox.fullViewLine : SecretText.Strict.hiddenLine) : text(ask.detail)
            ask.title = ask.macOnly == true ? nil : ask.title.map(text)
            ask.options = ask.macOnly == true ? nil : ask.options?.map(text)
            if ask.macOnly == true { ask.allowFreeform = nil }
            return ask
        }
        return copy
    }

    public static func todayEvents(_ value: TodayEvents) -> TodayEvents {
        var copy = value
        copy.events = value.events.map { event in
            var event = event
            event.title = text(event.title)
            event.location = event.location.map(text)
            return event
        }
        return copy
    }

    private static func codexPrompt(_ draft: CodexPromptDraft) -> CodexPromptDraft {
        var copy = draft
        copy.original = text(draft.original)
        copy.text = text(draft.text)
        copy.note = text(draft.note)
        copy.model = text(draft.model)
        return copy
    }

    private static func plan(_ plan: WorkPlan) -> WorkPlan {
        var copy = plan
        copy.goal = text(plan.goal)
        copy.projectPath = text(plan.projectPath)
        copy.steps = plan.steps.map { step in
            var step = step
            step.title = text(step.title)
            step.instruction = text(step.instruction)
            return step
        }
        return copy
    }

    private static func info(_ info: HostInfo) -> HostInfo {
        var copy = info
        copy.name = text(info.name)
        copy.projectPath = text(info.projectPath)
        copy.wakeMAC = info.wakeMAC.flatMap { isWakeMAC($0) ? $0 : nil }
        return copy
    }

    private static func isWakeMAC(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == 17 && bytes.indices.allSatisfy { index in
            index % 3 == 2 ? bytes[index] == UInt8(ascii: ":")
                : (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(bytes[index])
        }
    }

    private static let knownUsage: [(id: String, scope: String?)] = [
        ("five_hour", nil), ("seven_day", nil), ("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet"),
        ("codex.primary", nil), ("codex.secondary", nil),
    ]

    private static func usage(_ snapshot: PlanUsageSnapshot) -> PlanUsageSnapshot {
        var copy = snapshot
        copy.readings = snapshot.readings.map { reading in
            var reading = reading
            reading.windows = reading.windows.enumerated().map { index, window in
                if knownUsage.contains(where: { $0.id == window.id && $0.scope == window.scope }) { return window }
                var window = window
                window.id = "darvis.\(reading.agent.rawValue).\(index + 1)"
                window.scope = nil
                return window
            }
            return reading
        }
        return copy
    }

    public static func approvalWasMasked(_ request: CodexApprovalRequest) -> Bool {
        approval(request) != request
    }

    private static func approval(_ request: CodexApprovalRequest) -> CodexApprovalRequest {
        var copy = request
        copy.command = text(request.command)
        copy.cwd = text(request.cwd)
        copy.reason = text(request.reason)
        copy.standing = text(request.standing)
        copy.irreversible = text(request.irreversible)
        copy.canvasBox = request.canvasBox.map { CanvasBoxPin(id: $0.id) }
        copy.files = request.files.map { file in
            var file = file
            file.path = text(file.path)
            file.diff = text(file.diff)
            file.movePath = text(file.movePath)
            return file
        }
        return copy
    }

    private static func input(_ request: CodexInputRequest) -> CodexInputRequest {
        var copy = request
        copy.questions = request.questions.map { question in
            var question = question
            question.header = text(question.header)
            question.question = text(question.question)
            question.options = question.options.map { option in
                var option = option
                option.label = text(option.label)
                option.description = text(option.description)
                return option
            }
            return question
        }
        return copy
    }

    private static func page(_ content: WebPageContent) -> WebPageContent {
        var copy = content
        copy.title = text(content.title)
        copy.sourceURL = url(content.sourceURL)
        copy.text = text(content.text)
        if var product = content.product {
            product.title = text(product.title)
            product.displayedPrice = text(product.displayedPrice)
            product.availabilityText = text(product.availabilityText)
            product.options = product.options.map { option in
                var option = option
                option.name = text(option.name)
                option.value = text(option.value)
                return option
            }
            copy.product = product
        }
        return copy
    }

    private static func research(_ result: ResearchResult) -> ResearchResult {
        var copy = result
        copy.summary = text(result.summary)
        copy.caveats = result.caveats.map { text($0) }
        copy.candidates = result.candidates.enumerated().map { index, source in
            var source = source
            if SecretText.Strict.trips(source.sourceURL.absoluteString),
               var parts = URLComponents(url: url(source.sourceURL), resolvingAgainstBaseURL: false) {
                parts.fragment = "hidden-\(index + 1)"
                source.sourceURL = parts.url ?? placeholderURL
            }
            source.name = text(source.name)
            source.issue = text(source.issue)
            source.points = source.points.map { point in
                var point = point
                point.label = text(point.label)
                point.value = text(point.value)
                point.quote = text(point.quote)
                return point
            }
            source.page = source.page.map(page)
            return source
        }
        return copy
    }

    private static func mission(_ state: MissionState) -> MissionState {
        var copy = state
        copy.goal = text(state.goal)
        copy.narration = text(state.narration)
        copy.csvPath = text(state.csvPath)
        copy.columns = state.columns.map { text($0) }
        copy.rows = state.rows.map { row in
            var row = row
            row.cells = row.cells.map { text($0) }
            row.sourceURL = text(row.sourceURL)
            row.quote = text(row.quote)
            return row
        }
        copy.drafts = state.drafts.map { draft in
            var draft = draft
            draft.recipient = text(draft.recipient)
            draft.channel = text(draft.channel)
            draft.url = text(draft.url)
            draft.text = text(draft.text)
            return draft
        }
        copy.steps = state.steps.map { step in
            var step = step
            step.text = text(step.text)
            step.url = text(step.url)
            return step
        }
        return copy
    }

    private static func workPlan(_ state: WorkPlanState) -> WorkPlanState {
        var copy = state
        copy.plan = plan(state.plan)
        copy.results = state.results.map { result in
            var result = result
            result.output = text(result.output)
            result.error = text(result.error)
            result.artifact = result.artifact.map { WorkArtifact(path: text($0.path), sha256: $0.sha256) }
            result.screenEvidence = result.screenEvidence.map(screen)
            if var check = result.draftCheck {
                check.screenQuotes = check.screenQuotes?.mapValues { text($0) }
                if SecretText.Strict.trips(check.requirements.sentenceRule) {
                    check.requirements.sentenceRule = SecretText.Strict.hiddenLine
                }
                result.draftCheck = check
            }
            return result
        }
        return copy
    }

    private static func screen(_ evidence: ScreenEvidence) -> ScreenEvidence {
        var copy = evidence
        copy.url = url(evidence.url)
        copy.title = text(evidence.title)
        copy.issue = text(evidence.issue)
        copy.scope = text(evidence.scope)
        copy.frames = evidence.frames.map { WorkArtifact(path: text($0.path), sha256: $0.sha256) }
        copy.readingAreaIssue = text(evidence.readingAreaIssue)
        copy.regions = evidence.regions.map { region in
            var region = region
            region.text = text(region.text)
            region.originalText = text(region.originalText)
            region.independentText = text(region.independentText)
            region.crossCheckIssue = text(region.crossCheckIssue)
            if var reading = region.reading {
                reading.original.text = text(reading.original.text)
                reading.acceptedText = text(reading.acceptedText)
                reading.attempts = reading.attempts.map { attempt in
                    var attempt = attempt
                    attempt.vision = attempt.vision.map { reading in
                        var reading = reading
                        reading.text = text(reading.text)
                        return reading
                    }
                    if var other = attempt.independent {
                        other.text = text(other.text)
                        attempt.independent = other
                    }
                    return attempt
                }
                region.reading = reading
            }
            return region
        }
        return copy
    }
}
