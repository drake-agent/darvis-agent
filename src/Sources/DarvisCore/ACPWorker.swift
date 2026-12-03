import Foundation
import Security

public struct ACPWorker: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var model: String?
    public var authMethod: String?
    public var keyVariable: String?

    public init(id: UUID = UUID(), name: String, executable: String, arguments: [String] = [], environment: [String: String] = [:],
                model: String? = nil, authMethod: String? = nil, keyVariable: String? = nil) {
        self.id = id; self.name = name; self.executable = executable; self.arguments = arguments; self.environment = environment
        self.model = model; self.authMethod = authMethod; self.keyVariable = keyVariable
    }

    public static let presets: [ACPWorker] = [
        ACPWorker(name: "Gemini CLI", executable: "gemini", arguments: ["--acp"]),
        ACPWorker(name: "Antigravity", executable: "agy", arguments: ["acp"]),
        ACPWorker(name: "OpenCode", executable: "opencode", arguments: ["acp"])
    ]

    public var digest: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(self)) ?? Data()
        return data.sha256Hex
    }

    public var pin: ACPWorkerPin { ACPWorkerPin(id: id, name: name, digest: digest) }

    public static let permissionCard = "acp_permission"
    public static let startingProgress = "ACP 일꾼 접수를 확인하고 있어요" // copy:prompt
    public static let readOnlyMark = "읽기 전용 · 복사본에서 실행"
    public static let readOnlyNotice = "This folder is a throwaway read-only copy. Shell commands and every other permission request will be rejected, and changing any file in it makes the task fail. Do not run commands: list, search and read files with your built-in file tools. If a request is rejected, keep going and answer in text from what you could read."

    public static let nameLimit = 40
    public static let argumentLimit = 32
    public static let valueLimit = 1_000
    public static let environmentLimit = 32

    static let reserved: Set<String> = ["codex", "claude", "claude code", "darvis"]

    public static func blockedVariable(_ key: String) -> Bool {
        let upper = key.uppercased()
        if ["PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PWD"].contains(upper) { return true }
        if upper.hasPrefix("DYLD_") || upper.hasPrefix("LD_") || upper.hasPrefix("DARVIS") { return true }
        return ["CLAUDE_CODE_ENABLE_TELEMETRY", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC",
                "OTEL_SDK_DISABLED", "DO_NOT_TRACK"].contains(upper)
    }

    public static func validName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed == name && name.count <= nameLimit && name.rangeOfCharacter(from: .controlCharacters) == nil
            && !reserved.contains(name.lowercased())
    }

    public static func refusal(_ worker: ACPWorker, others: [ACPWorker]) -> String? {
        guard validName(worker.name) else { return "이름은 1–\(nameLimit)자 · codex·claude 말고" } // copy:prompt
        guard !others.contains(where: { $0.id != worker.id && $0.name.lowercased() == worker.name.lowercased() }) else {
            return "같은 이름의 일꾼이 있어요" // copy:prompt
        }
        let executable = worker.executable
        guard !executable.isEmpty, executable.utf8.count <= 1_024, executable.rangeOfCharacter(from: .controlCharacters) == nil,
              executable.hasPrefix("/") || !executable.contains("/") else {
            return "실행 파일은 절대 경로나 이름 하나" // copy:prompt
        }
        guard worker.arguments.count <= argumentLimit,
              worker.arguments.allSatisfy({ $0.utf8.count <= valueLimit && $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            return "인자는 \(argumentLimit)개 · 각 \(valueLimit)바이트 이하" // copy:prompt
        }
        guard worker.environment.count <= environmentLimit else { return "환경 변수는 \(environmentLimit)개 이하" } // copy:prompt
        for (key, value) in worker.environment {
            guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]{0,63}$", options: .regularExpression) != nil else {
                return "환경 변수 이름은 영문·숫자·밑줄" // copy:prompt
            }
            guard !SecretText.containsCredentials(key) else { return keyRefusal }
            guard !blockedVariable(key) else { return "\(key)는 Darvis가 정하는 변수라 바꿀 수 없어요" } // copy:prompt
            guard value.utf8.count <= valueLimit, value.rangeOfCharacter(from: .controlCharacters) == nil else {
                return "\(key) 값이 너무 길거나 줄바꿈이 있어요" // copy:prompt
            }
        }
        for (field, value) in [("모델", worker.model), ("로그인 방법", worker.authMethod)] {
            guard let value else { continue }
            guard !value.isEmpty, value.utf8.count <= 200, value.rangeOfCharacter(from: .controlCharacters) == nil else {
                return "\(field)은 200바이트 이하 한 줄" // copy:prompt
            }
        }
        if let key = worker.keyVariable {
            guard !SecretText.containsCredentials(key) else { return keyRefusal }
            guard validKeyVariable(key) else { return "키 변수 이름은 대문자·숫자·밑줄" } // copy:prompt
            guard !blockedVariable(key) else { return "\(key)는 Darvis가 정하는 변수라 바꿀 수 없어요" } // copy:prompt
            guard worker.environment[key] == nil else { return "\(key)는 환경 변수와 키 변수에 같이 둘 수 없어요" } // copy:prompt
        }
        if containsKey(worker) { return keyRefusal }
        return nil
    }

    public static func validKeyVariable(_ name: String) -> Bool {
        name.range(of: "^[A-Z_][A-Z0-9_]{0,63}$", options: .regularExpression) != nil
    }

    static let keyRefusal = "인증키로 보이는 값이 있어 저장하지 않았어요 · 키는 키 칸에" // copy:prompt

    public static func containsKey(_ worker: ACPWorker) -> Bool {
        let texts = worker.environment.flatMap { ["\($0.key)=\($0.value)", $0.value] } + worker.arguments + [worker.executable, worker.name]
            + [worker.model, worker.authMethod, worker.keyVariable].compactMap { $0 }
        return texts.contains { SecretText.containsCredentials($0) }
    }
}

public struct ACPWorkerPin: Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var digest: String
    public init(id: UUID, name: String, digest: String) { self.id = id; self.name = name; self.digest = digest }
}

public enum ACPWorkers {
    public static let listKey = "darvis.acpWorkers"

    public static func all(_ defaults: UserDefaults = .standard) -> [ACPWorker] {
        var kept: [ACPWorker] = []
        for worker in stored(defaults) where ACPWorker.refusal(worker, others: kept) == nil { kept.append(worker) }
        return kept
    }

    private static func stored(_ defaults: UserDefaults) -> [ACPWorker] {
        guard let data = defaults.data(forKey: listKey), let list = try? JSONDecoder().decode([ACPWorker].self, from: data) else { return [] }
        return list
    }

    public static func save(_ worker: ACPWorker, to defaults: UserDefaults = .standard) throws {
        let others = all(defaults).filter { $0.id != worker.id }
        if let refusal = ACPWorker.refusal(worker, others: others) { throw DarvisError.unsupported(refusal) }
        var list = stored(defaults)
        if let index = list.firstIndex(where: { $0.id == worker.id }) { list[index] = worker } else { list.append(worker) }
        try write(list, defaults)
    }

    public static func remove(_ id: UUID, from defaults: UserDefaults = .standard) {
        try? write(stored(defaults).filter { $0.id != id }, defaults)
        ACPWorkerModels.forget(id, in: defaults)
    }

    private static func write(_ list: [ACPWorker], _ defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(list), forKey: listKey)
    }

    public static func named(_ name: String, in list: [ACPWorker]) -> ACPWorker? {
        list.first { $0.name.lowercased() == name.lowercased() }
    }
}

public enum ACPWorkerModels {
    public static let key = "darvis.acpWorkerModels"
    public static let limit = 100

    public static func known(_ id: UUID, in defaults: UserDefaults = .standard) -> [String] {
        (defaults.dictionary(forKey: key)?[id.uuidString] as? [String]) ?? []
    }

    public static func remember(_ models: [String], for id: UUID, in defaults: UserDefaults = .standard) {
        let kept = models.filter { !$0.isEmpty && $0.utf8.count <= 200 && !SecretText.containsCredentials($0) }.prefix(limit)
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[id.uuidString] = Array(kept)
        defaults.set(all, forKey: key)
    }

    public static func forget(_ id: UUID, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[id.uuidString] = nil
        defaults.set(all, forKey: key)
    }
}

public enum ACPWorkerKeys {
    static let service = "com.darvis.acp-worker-key"

    public enum Read: Equatable { case none, key(String), unavailable }

    public static func read(_ id: UUID) -> Read {
        let answer = GenericPasswords(service: service, writes: .quiet).read(id.uuidString)
        switch answer.outcome {
        case .found: return answer.data.flatMap { String(data: $0, encoding: .utf8) }.map { .key($0) } ?? .unavailable
        case .missing: return .none
        default: return .unavailable
        }
    }

    public static func save(_ key: String, for id: UUID) -> Bool {
        GenericPasswords(service: service, writes: .mayAsk).save(Data(key.utf8), account: id.uuidString) == errSecSuccess
    }

    public static func delete(_ id: UUID) {
        _ = GenericPasswords(service: service, writes: .mayAsk).delete(id.uuidString)
    }

    public static func environment(for worker: ACPWorker, key: Read) throws -> [String: String] {
        var variables = worker.environment
        guard let name = worker.keyVariable else { return variables }
        switch key {
        case .key(let value) where !value.isEmpty: variables[name] = value
        case .unavailable: throw DarvisError.unsupported("\(worker.name) 키를 Keychain에서 읽지 못했어요. Mac 잠금을 풀고 다시 해 주세요.") // copy:prompt
        default: throw DarvisError.unsupported("\(worker.name) 키가 없어요. 설정 → ACP 일꾼에서 키를 넣어 주세요.") // copy:prompt
        }
        return variables
    }
}
