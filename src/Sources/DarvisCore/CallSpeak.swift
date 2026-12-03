import Foundation

public enum CallSpeakChannel: String, Equatable, Sendable {
    case voice
    case notch
    case push
    case silent
}

public enum CallUpdateKind: String, Equatable, Sendable {
    case progress
    case failure
    case decision
    case result
}

public enum CallSpeakRouter {
    public static func worthSaying(_ kind: CallUpdateKind) -> Bool {
        kind != .progress
    }

    public static func route(kind: CallUpdateKind, live: Bool, listening: Bool, voiceOn: Bool) -> CallSpeakChannel {
        guard worthSaying(kind) else { return .silent }
        guard live else { return .push }
        if listening || !voiceOn { return .notch }
        return .voice
    }

    public static func speaksAfterRelease(kind: CallUpdateKind, live: Bool, listening: Bool, voiceOn: Bool) -> Bool {
        worthSaying(kind) && live && listening && voiceOn
    }

    public static func wrap() -> [CallSpeakChannel] {
        [.notch, .push]
    }
}

public enum CallJobWrap {
    public static func pending(_ jobs: [CallJob]) -> [CallJob] {
        jobs.filter { job in
            (job.state == .done || job.state == .failed) && !job.resultDelivered
        }
    }

    public static func lines(from jobs: [CallJob]) -> [String] {
        pending(jobs).prefix(3).map { job in
            let text = job.summary ?? job.result ?? job.text
            let sentence = CallJobReport.make(id: job.id, text: text).sentence
            return sentence.isEmpty ? "\(job.id)번 끝났어요" : sentence
        }
    }
}

public enum CallJobPush {
    public static func phoneSafe(jobID: String, result: String?) -> String {
        _ = result
        let line = jobID.isEmpty ? "통화가 끝났어요" : "\(jobID)번 끝났어요"
        return SecretText.redact(line).text
    }
}

public enum CallJobDelivery {
    public static func kind(for state: CallJobState) -> CallUpdateKind? {
        switch state {
        case .done: return .result
        case .failed: return .failure
        case .needsApproval: return .decision
        case .queued, .running, .cancelled: return nil
        }
    }

    public static func shouldSend(_ job: CallJob) -> Bool {
        guard kind(for: job.state) != nil else { return false }
        if job.state == .needsApproval {
            if job.decisionNotified { return false }
            if job.pushSent, job.pushedState == .needsApproval { return false }
            return true
        }
        if job.resultDelivered { return false }
        if job.pushSent, job.pushedState == job.state { return false }
        return true
    }
}
