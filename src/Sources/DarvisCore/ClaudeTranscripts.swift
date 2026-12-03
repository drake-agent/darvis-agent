import Foundation

public enum ClaudeTranscripts {
    public static func root(environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: String = NSHomeDirectory()) -> String {
        for key in ["DARVIS_CLAUDE_CONFIG_DIR", "CLAUDE_CONFIG_DIR"] {
            if let value = environment[key], !value.isEmpty { return value }
        }
        return (home as NSString).appendingPathComponent(CodingAgent.claude.configFolder)
    }

    public static func projectFolder(_ cwd: String) -> String {
        String(cwd.unicodeScalars.map { scalar -> Character in
            (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))) ? Character(scalar) : "-"
        })
    }

}
