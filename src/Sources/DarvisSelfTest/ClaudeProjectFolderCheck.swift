import Foundation
import DarvisCore
import DarvisHost

func claudeProjectFolderCheck() async throws {
    let cwd = "/Users/x/Alex workspace/my_repo.v2"
    let folder = "-Users-x-Alex-workspace-my-repo-v2"
    let session = "0b9e6f1c-2d3a-4b5c-8d7e-6f5a4b3c2d1e"

    try require(ClaudeTranscripts.projectFolder(cwd) == folder, "project folder: space, _ and . all become -, case kept")
    try require(ClaudeTranscripts.projectFolder("/Users/builder/Alex workspace") == "-Users-builder-Alex-workspace"
                && ClaudeTranscripts.projectFolder("/Users/builder/work/cards/darvis.t-two-different-claude-code-project-folder/tmp/space dir/my_repo.v2")
                    == "-Users-builder-work-cards-darvis-t-two-different-claude-code-project-folder-tmp-space-dir-my-repo-v2",
                "project folder matches the folders Claude Code made on disk")
}
