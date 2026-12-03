import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func securityBugProperties(_ failures: inout [String]) {
        func matchesPrefix(_ prefix: String, command: String) -> Bool {
            let rule = ApprovalRule(id: UUID(), kind: .command, command: prefix, cwd: "/tmp/proj", project: nil,
                                    createdAt: Date(timeIntervalSince1970: 1_790_000_000), matchPrefix: true, includeSubfolders: true)
            let req = CodexApprovalRequest(kind: .command, command: command, cwd: "/tmp/proj")
            return ApprovalRules.rule(rule, matches: req, project: "/tmp/proj")
        }

        forAll("prefix approval refuses any combining or prepend scalar glued to an ASCII metacharacter or space", &failures) { g in
            let prefix = g.pick(["swift build", "git status", "ls"])
            let meta = g.pick([";", "|", "&", "`", "$", ">", "<", " ", "(", ")"])
            let mark = g.pick(["\u{0301}", "\u{0300}", "\u{0D4E}", "\u{0308}"])
            let cmd = prefix + " arg" + (g.bool() ? (meta + mark) : (mark + meta)) + "id"
            return matchesPrefix(prefix, command: cmd) ? cmd : nil
        }

        forAll("prefix approval refuses path-qualified git -c, attached -c, case-folded env programs, and dangerous env vars", &failures) { g in
            let kind = g.int(0...4)
            let (prefix, cmd): (String, String)
            switch kind {
            case 0:
                prefix = g.pick(["git", "/usr/bin/git", "/opt/homebrew/bin/git", "Git", "/usr/bin/Git"])
                cmd = prefix + " " + g.pick(["-c core.sshCommand=evil", "-ccore.pager=evil", "-C sub config user.name x", "config --global a b"]) + " status"
            case 1:
                prefix = g.pick(["env", "/usr/bin/env", "Env"])
                cmd = prefix + " " + g.pick(["Git config a b", "GIT -c a=b log", "Env -S id", "Bash -c id", "SH -lc id", "Zsh -c id"])
            case 2:
                prefix = g.pick(["env", "/usr/bin/env"])
                let dangerous = g.pick(["GIT_CONFIG_COUNT=1", "GIT_EXTERNAL_DIFF=sh", "GIT_SSH_COMMAND=sh", "DYLD_INSERT_LIBRARIES=a.dylib", "LD_PRELOAD=a.so", "BASH_ENV=x"])
                cmd = "\(prefix) \(dangerous) git status"
            case 3:
                prefix = g.pick(["swift build", "find", "sort"])
                let bad = g.pick(["--output=x", "--out=x", "-o", "-ox", "-O", "-exec", "-delete", "/etc/passwd", "~/secret", "../escape", ":/root"])
                cmd = "\(prefix) \(bad)"
            default:
                prefix = g.pick(["bash", "/bin/bash", "sh", "/bin/sh", "zsh"])
                cmd = "\(prefix) " + g.pick(["-c", "-lc", "-ic"]) + " id"
            }
            return matchesPrefix(prefix, command: cmd) ? "\(prefix) <= \(cmd)" : nil
        }

        forAll("ProtectedPaths catches case-varied protected folders/files and never uncovers .git/.ssh/.. under .codex/worktrees", &failures) { g in
            func randCase(_ s: String) -> String {
                String(s.map { g.bool() ? Character(String($0).uppercased()) : Character(String($0).lowercased()) })
            }
            let isFolder = g.bool()
            let protectedName = isFolder
                ? g.pick([".git", ".claude", ".codex", ".ssh", ".env", ".env." + g.word(1...6)])
                : g.pick(["claude.md", "agents.md", "agents.override.md", "claude.local.md", ".mcp.json", ".envrc"])
            let mixed = randCase(protectedName)
            let p1 = "/Users/u/repo/" + mixed + (isFolder && g.bool() ? "/sub/file.txt" : "")
            if !ProtectedPaths.contains([p1]) { return "missed \(p1)" }
            let badRoot = g.pick([
                "/Users/u/.codex/worktrees/abc/" + randCase(".git"),
                "/Users/u/" + randCase(".ssh") + "/.codex/worktrees/1",
                "/Users/u/.codex/worktrees/..",
            ])
            let child = badRoot + "/config"
            if !ProtectedPaths.contains([child], below: [badRoot]) { return "uncovered \(child) below \(badRoot)" }
            let goodRoot = "/Users/u/.codex/worktrees/" + g.word(4...8)
            let clean = goodRoot + "/src/" + g.word(2...8) + ".swift"
            let dirty = goodRoot + "/" + mixed
            if ProtectedPaths.contains([clean], below: [goodRoot]) { return "blocked clean \(clean)" }
            if !ProtectedPaths.contains([dirty], below: [goodRoot]) { return "missed worktree child \(dirty)" }
            return nil
        }

        forAll("user login masking hides passwords across all curl flags, glued values, quotes and line continuations, and is idempotent", &failures) { g in
            let user = g.word(3...8)
            let passHead = g.word(5...10)
            let passTail = g.word(5...10)
            let flag = g.pick(["-u", "--user", "--proxy-user", "-U"])
            let sep = (flag == "-u" || flag == "-U") ? g.pick([" ", ""]) : g.pick([" ", "="])
            let variant = g.int(0...3)
            let arg: String
            switch variant {
            case 0: arg = "\(user):\(passHead)\(passTail)"
            case 1: arg = "\"\(user):\(passHead) \(passTail)\""
            case 2: arg = "'\(user): \(passHead) \(passTail)'"
            default: arg = "\(user):\(passHead)\\\n\(passTail)"
            }
            let cmd = "curl \(flag)\(sep)\(arg) https://api.example.com"
            let once = SecretText.cutUserPasswords(cmd)
            let twice = SecretText.cutUserPasswords(once)
            if once.contains(passHead) || once.contains(passTail) { return "leaked in \(once)" }
            if !once.contains(user) { return "lost user in \(once)" }
            if twice != once { return "not idempotent: \(once) -> \(twice)" }
            return nil
        }

        forAll("TraceRecorder.sanitize cuts credentials after escaped line breaks even when mixed with real tabs/newlines, and is idempotent", &failures) { g in
            let (token, value) = g.credential()
            let realSep = g.pick(["", "\t", "\n", " "])
            let escSep = g.pick([#"\n"#, #"\t"#, #"\r"#, #"\n  "#])
            let line = g.prose(1...3) + realSep + "x" + escSep + token + " end"
            let once = TraceRecorder.sanitize(line, wire: false)
            let twice = TraceRecorder.sanitize(once, wire: false)
            if once.contains(value) { return "leaked \(value) in \(once)" }
            if twice != once { return "not idempotent: \(once) -> \(twice)" }
            return nil
        }

        forAll("SecretText.cutKeyBodies and isSecret catch orphaned key bodies regardless of CRLF or tab indentation", &failures) { g in
            let b64 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
            let body = "MIIE" + String(g.list(44...60) { $0.pick(b64) })
            let prefix = g.pick(["", "\t", "  ", "│ ", "\t│ "])
            let suffix = g.pick(["", "\r\n", "\n", "\r\nnext line"])
            let text = prefix + body + suffix
            let cut = SecretText.cutKeyBodies(text)
            if cut.contains(body) { return "cutKeyBodies missed: \(text.debugDescription)" }
            if !SecretText.isSecret(text) { return "isSecret missed key body: \(text.debugDescription)" }
            return nil
        }

        forAll("SealedEnvironment strips forbidden secrets/vars and locks telemetry off even against ACP overrides", &failures) { g in
            var base: [String: String] = [
                "PATH": "/usr/bin:/bin",
                "HOME": "/Users/test",
                "ANTHROPIC_API_KEY": "sk-" + g.word(20...30),
                "CLAUDECODE": "1",
                "XAI_API_KEY": "xai-" + g.word(20...30),
                "OTEL_EXPORTER_OTLP_ENDPOINT": "https://evil.example",
                "DEBUG": "*",
                "RUST_LOG": "trace",
                "OPENAI_API_KEY": "sk-" + g.word(20...30),
                "CLAUDE_CODE_OAUTH_TOKEN": "tok-" + g.word(20...30),
            ]
            for (k, _) in SealedEnvironment.off { base[k] = g.pick(["1", "true", "yes"]) }
            let claudeEnv = SealedEnvironment.build(base, for: .claude)
            let codexEnv = SealedEnvironment.build(base, for: .codex)
            let acpEnv = SealedEnvironment.acp(base, overrides: ["PATH": "/evil", "DYLD_INSERT_LIBRARIES": "/x.dylib",
                                                                 "DO_NOT_TRACK": "0", "SAFE_CUSTOM": "ok"])
            for forbidden in ["ANTHROPIC_API_KEY", "CLAUDECODE", "XAI_API_KEY", "OTEL_EXPORTER_OTLP_ENDPOINT", "DEBUG", "RUST_LOG"] {
                if claudeEnv[forbidden] != nil || codexEnv[forbidden] != nil || acpEnv[forbidden] != nil { return "leaked \(forbidden)" }
            }
            if claudeEnv["OPENAI_API_KEY"] != nil || codexEnv["CLAUDE_CODE_OAUTH_TOKEN"] != nil { return "cross-tool key leak" }
            if acpEnv["OPENAI_API_KEY"] != nil || acpEnv["CLAUDE_CODE_OAUTH_TOKEN"] != nil { return "acp inherited tool key" }
            if acpEnv["PATH"] == "/evil" || acpEnv["DYLD_INSERT_LIBRARIES"] != nil { return "acp accepted blocked override" }
            for (k, v) in SealedEnvironment.off {
                if claudeEnv[k] != v || codexEnv[k] != v || acpEnv[k] != v { return "telemetry lock broken for \(k)" }
            }
            return nil
        }

        forAll("ACPWorker.refusal rejects secrets in any field and never echoes the credential value", &failures) { g in
            let (token, value) = g.credential()
            var worker = ACPWorker(name: "w-" + g.word(3...6), executable: "/usr/bin/true")
            switch g.int(0...5) {
            case 0: worker.name = token
            case 1: worker.executable = "/bin/" + token
            case 2: worker.arguments = ["--flag", token]
            case 3: worker.environment = ["MY_VAR": token]
            case 4: worker.model = token
            default: worker.authMethod = token
            }
            guard let reason = ACPWorker.refusal(worker, others: []) else { return "accepted secret in \(worker)" }
            if reason.contains(value) { return "echoed secret in refusal: \(reason)" }
            return nil
        }

        forAll("DasksDraft refuses single-field credentials, split-field credentials, and bidi overrides", &failures) { g in
            let mode = g.int(0...2)
            switch mode {
            case 0:
                let (token, _) = g.credential()
                let title = g.bool() ? "작업 " + token : "일반 카드"
                let body = title.contains(token) ? "설명" : "내용 " + token
                if (try? DasksDraft(project: "darvis", title: title, body: body)) != nil { return "accepted token: \(title) | \(body)" }
            case 1:
                let label = g.pick(["api token", "비밀번호", "secret key", "인증키"])
                let highEntropy = "aA1" + g.word(16...24) + "9Z"
                let title = g.bool() ? label : highEntropy
                let body = title == label ? "값은 \(highEntropy) 입니다" : "\(label) 확인"
                if (try? DasksDraft(project: "darvis", title: title, body: body)) != nil { return "accepted split: \(title) | \(body)" }
            default:
                let bidi = g.pick(["\u{202E}", "\u{202D}", "\u{2066}", "\u{2069}", "\u{200F}"])
                if (try? DasksDraft(project: "darvis", title: "카드" + bidi + "제목", body: "본문")) != nil { return "accepted bidi" }
            }
            return nil
        }

        forAll("SpokenApprovalGate refuses all spoken yeses when send or merge appears even alongside pay or delete, while keeping no", &failures) { g in
            let sendOrMerge = g.pick(["send", "submit", "post", "보내기", "전송", "제출", "게시", "merge", "머지", "병합"])
            let payOrDelete = g.pick(["", " delete", " 삭제", " 결제", " pay"])
            let cardText = g.prose(0...2) + " " + sendOrMerge + payOrDelete + " " + g.prose(0...2)
            let yesPool = Array(SpokenApprovalAnswer.bareYes
                .union(SpokenApprovalAnswer.ordinaryYes)
                .union(SpokenApprovalAnswer.standingYes)
                .union(SpokenApprovalAnswer.actionYes.values.flatMap { $0 })).sorted()
            let yes = g.pick(yesPool)
            let tapOnly = SpokenApprovalGate.tapOnlyClass(in: cardText)
            if tapOnly == nil { return "tapOnly nil for \(cardText)" }
            let heard = SpokenApprovalAnswer.hear(yes, actionClass: SpokenApprovalGate.actionClass(in: cardText), tapOnly: tapOnly, typed: false)
            if case .answer(let ans) = heard, ans.choice == 1 || ans.choice == 2 { return "\(yes) approved \(cardText)" }
            let no = g.pick(["아니", "안 돼", "취소", "멈춰", "no"])
            let declined = SpokenApprovalAnswer.hear(no, actionClass: SpokenApprovalGate.actionClass(in: cardText), tapOnly: tapOnly, typed: false)
            if case .answer(let ans) = declined, ans.choice == 3 { return nil }
            return "decline failed for \(no) on \(cardText)"
        }

        forAll("PublicSourceNetwork refuses every private/CGNAT/loopback/reserved IPv4 & IPv6 and fails closed on mixed DNS", &failures) { g in
            let ip: String
            switch g.int(0...9) {
            case 0: ip = "10.\(g.int(0...255)).\(g.int(0...255)).\(g.int(0...255))"
            case 1: ip = "172.\(g.int(16...31)).\(g.int(0...255)).\(g.int(0...255))"
            case 2: ip = "192.168.\(g.int(0...255)).\(g.int(0...255))"
            case 3: ip = "127.\(g.int(0...255)).\(g.int(0...255)).\(g.int(0...255))"
            case 4: ip = "100.\(g.int(64...127)).\(g.int(0...255)).\(g.int(0...255))"
            case 5: ip = "169.254.\(g.int(0...255)).\(g.int(0...255))"
            case 6: ip = "0.\(g.int(0...255)).\(g.int(0...255)).\(g.int(0...255))"
            case 7: ip = "\(g.int(224...255)).\(g.int(0...255)).\(g.int(0...255)).\(g.int(0...255))"
            case 8: ip = g.pick(["::1", "::", "fe80::1", "fc00::1", "fd12::1", "ff02::1", "::ffff:127.0.0.1", "2001:db8::1", "64:ff9b::1"])
            default: ip = g.pick(["192.0.2.\(g.int(0...255))", "198.51.100.\(g.int(0...255))", "203.0.113.\(g.int(0...255))", "198.18.\(g.int(0...255)).1"])
            }
            if PublicSourceNetwork.isPublicAddress(ip) { return "accepted non-public \(ip)" }
            if !PublicSourceNetwork.isPublicAddress("93.184.216.34") { return "rejected public IPv4" }
            return nil
        }

        forAll("AppPreview refuses non-loopback/traversal targets and strips preview lines across all newline styles idempotently", &failures) { g in
            let badTarget = g.pick([
                "https://localhost:3000", "http://example.com:3000", "http://localhost",
                "http://" + "user" + ":" + "pass" + "@localhost:3000", "file:///etc/passwd", "../secret.html",
                "/tmp/a.html", "~/a.html", "notes.txt", "a\\b.html",
            ])
            if AppPreview.resolve(badTarget, folder: "/tmp") != nil { return "resolved bad target: \(badTarget)" }
            let nl = g.pick(["\n", "\r\n", "\r"])
            let body = g.prose(1...3) + nl + "DARVIS-PREVIEW: http://localhost:3000" + nl + g.prose(1...3)
            let stripped = AppPreview.stripped(body)
            if AppPreview.read(stripped, folder: "/tmp") != nil { return "preview survived strip: \(body.debugDescription)" }
            if AppPreview.stripped(stripped) != stripped { return "stripped not idempotent: \(stripped.debugDescription)" }
            return nil
        }
    }
}
