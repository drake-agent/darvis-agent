import Foundation
import DarvisCore

func designRulesCheck() async throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
    let python = URL(fileURLWithPath: "/usr/bin/python3")
    func run(_ script: String) async -> (status: Int32, output: String) {
        let path = repo.appendingPathComponent(script).path
        let command = ChildProcess.Command(executable: python, arguments: ["-I", path],
                                           environment: ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"], input: Data())
        return await ChildProcess.executeLocal(command, timeout: 120)
    }

    let tree = await run("scripts/check-design-rules.py")
    print(tree.output)
    fflush(stdout)
    try require(tree.status == 0, "design rules: no new raw design values (see the FAIL lines above)")

    let tests = await run("scripts/tests/test_check_design_rules.py")
    print(tests.status == 0 ? tests.output.split(separator: "\n").suffix(3).joined(separator: "\n") : tests.output)
    fflush(stdout)
    try require(tests.status == 0, "design rules: the checker's unit tests pass")
    print("DARVIS_DESIGN_RULES_OK")
}
