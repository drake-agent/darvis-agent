import Foundation
import DarvisHost

func chatEnvCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-chat-env-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    setenv("OTEL_LOG_RAW_API_BODIES", "1", 1)
    setenv("RUST_LOG", "trace", 1)
    setenv("ANTHROPIC_API_KEY", "secret-key", 1)
    defer {
        unsetenv("OTEL_LOG_RAW_API_BODIES")
        unsetenv("RUST_LOG")
        unsetenv("ANTHROPIC_API_KEY")
    }

    let codexDump = root.appendingPathComponent("codex-env.txt")
    let codexScript = root.appendingPathComponent("fake-codex.sh")
    let codexBody = "#!/bin/sh\nenv > '\(codexDump.path)'\nprintf '%s\\n' \"$@\" >> '\(codexDump.path)'\nexit 1\n"
    try codexBody.write(to: codexScript, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codexScript.path)
    let launch = CodexConversationServer.chatLaunch()
    let forbidden = ["OTEL_LOG_RAW_API_BODIES=", "RUST_LOG=", "ANTHROPIC_API_KEY="]
    try require(forbidden.allSatisfy { key in launch.environment[String(key.dropLast())] == nil },
                "chatLaunch drops telemetry, logging and the API key")
    try require(launch.environment["CLAUDE_CODE_ENABLE_TELEMETRY"] == "0" && launch.extraConfig == SealedEnvironment.codexConfig,
                "chatLaunch turns telemetry off and passes the Codex no-logging settings")
    let server = CodexConversationServer(executable: codexScript, tools: ConversationTools(), logDirectory: root,
                                         environment: launch.environment, extraConfig: launch.extraConfig)
    await server.warmUp()
    let codexDumped = (try? String(contentsOf: codexDump, encoding: .utf8)) ?? ""
    let codexClean = forbidden.allSatisfy { !codexDumped.contains($0) }
    let codexSettings = SealedEnvironment.codexConfig.allSatisfy { codexDumped.contains($0) }
    try require(!codexDumped.isEmpty && codexClean && codexDumped.contains("CLAUDE_CODE_ENABLE_TELEMETRY=0") && codexSettings,
                "the Codex chat child sees the sealed environment and the no-logging settings")
    await server.stop()

    let claudeDump = root.appendingPathComponent("claude-env.txt")
    let claudeScript = root.appendingPathComponent("fake-claude.sh")
    let claudeBody = "#!/bin/sh\nenv > '\(claudeDump.path)'\nexit 1\n"
    try claudeBody.write(to: claudeScript, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claudeScript.path)
    let claudeEnvironment = ClaudeConversation.chatEnvironment()
    try require(forbidden.allSatisfy { key in claudeEnvironment[String(key.dropLast())] == nil }
                && claudeEnvironment["CLAUDE_CODE_ENABLE_TELEMETRY"] == "0",
                "chatEnvironment drops telemetry, logging and the API key")
    let conversation = ClaudeConversation(executable: claudeScript, tools: ConversationTools(),
                                         workingDirectory: root.appendingPathComponent("work", isDirectory: true),
                                         timeout: .seconds(20), logDirectory: root, environment: claudeEnvironment)
    do {
        _ = try await conversation.turn(chain: UUID(), prompt: "안녕?", history: [], onDelta: { _ in })
    } catch {
    }
    let claudeDumped = (try? String(contentsOf: claudeDump, encoding: .utf8)) ?? ""
    let claudeClean = forbidden.allSatisfy { !claudeDumped.contains($0) }
    try require(!claudeDumped.isEmpty && claudeClean && claudeDumped.contains("CLAUDE_CODE_ENABLE_TELEMETRY=0"),
                "the Claude chat child sees the sealed environment")
    print("CHAT_ENV_OK")
}
