import Foundation

extension SelfTest {
    static func fixedBugPropertiesCheck() throws {
        var failures: [String] = []
        secretCutProperties(&failures)
        textFormattingProperties(&failures)
        parsingProperties(&failures)
        ruleProperties(&failures)
        securityBugProperties(&failures)
        logicBugProperties(&failures)
        guard failures.isEmpty else { throw CheckError.failed("fixed-bug properties:\n" + failures.joined(separator: "\n")) }
        print("FIXED_BUG_PROPERTIES_OK")
    }
}
