import Foundation
import DarvisCore

public enum SealedEnvironment {
    static let shared: Set<String> = ["PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "TERM", "__CF_USER_TEXT_ENCODING",
                                      "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "no_proxy", "all_proxy",
                                      "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS"]
    static let claude: Set<String> = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN"]
    static let codex: Set<String> = ["CODEX_HOME", "OPENAI_API_KEY"]

    package static let off: [String: String] = [
        "CLAUDE_CODE_ENABLE_TELEMETRY": "0", "DISABLE_TELEMETRY": "1", "DISABLE_ERROR_REPORTING": "1",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "OTEL_SDK_DISABLED": "true", "DO_NOT_TRACK": "1"]

    public static let codexConfig = ["otel.log_user_prompt=false", #"otel.exporter="none""#, #"history.persistence="none""#,
                                     "analytics.enabled=false",
                                     #"otel.trace_exporter="none""#, #"otel.metrics_exporter="none""#]

    public typealias Tool = CodingAgent

    public static func build(_ base: [String: String] = ProcessInfo.processInfo.environment, for tool: Tool) -> [String: String] {
        let allowed = shared.union(tool == .claude ? claude : codex)
        var result = base.filter { allowed.contains($0.key) || $0.key.hasPrefix("LC_") }
        for (key, value) in off { result[key] = value }
        return result
    }

    public static func acp(_ base: [String: String] = ProcessInfo.processInfo.environment, overrides: [String: String]) -> [String: String] {
        var result = base.filter { shared.contains($0.key) || $0.key.hasPrefix("LC_") }
        for (key, value) in overrides where !ACPWorker.blockedVariable(key) { result[key] = value }
        for (key, value) in off { result[key] = value }
        return result
    }
}
