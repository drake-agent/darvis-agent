import Foundation
import DarvisCore
import DarvisHost

func oneHomeCheck(_ check: (Bool, String) -> Void) {
    check(SSHCommand.arguments(host: "eve-test", remote: ["$HOME/.wiki/bin/darvis-recall.py"], connectTimeout: 4)
          == ["-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "eve-test", "$HOME/.wiki/bin/darvis-recall.py"],
          "ssh builder: a plain memory call keeps BatchMode, its 4 s connect timeout, host and script")
    check(SSHCommand.arguments(host: "studio-test", remote: ["echo up"], connectTimeout: 4, strictHostKey: true)
          == ["-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "-o", "StrictHostKeyChecking=yes", "studio-test", "echo up"],
          "ssh builder: the probe keeps its strict host key check")
    check(SSHCommand.arguments(host: "studio-test", remote: ["curl"], connectTimeout: 2, noTTY: true, keepAlive: true, strictHostKey: true)
          == ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=2", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
              "-o", "StrictHostKeyChecking=yes", "studio-test", "curl"],
          "ssh builder: a streamed call keeps -T, keep-alives and the strict host key")
    let socket = "/Users/test/Library/Application Support/Darvis/ssh/studio"
    let probe = SSHRemote(host: "studio-test", controlPath: socket)
    let line = probe.remoteLine(script: RemoteScripts.health, words: ["darvis", "python3"])
    check(line == "/bin/sh -c '\(RemoteScripts.health)' 'darvis' 'python3'"
          && line.map(probe.arguments(line:))
          == ["-T", "-x", "-a", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
              "-o", "ControlMaster=auto", "-o", "ControlPersist=120", "-S", socket, "-o", "LogLevel=ERROR", "--", "studio-test", line ?? ""],
          "ssh builder: the health probe keeps -T -x -a, keep-alives, the shared socket, LogLevel and -- before host and line")
    check(SSHCommand.command(host: "h", remote: ["r"], connectTimeout: 8, environment: [:], input: Data()).executable.path == "/usr/bin/ssh"
          && SSHRemote.ssh == SSHCommand.path, "ssh builder: one executable for both builders")
    check(OneMemorySearch().sshHost == MachineRegistry.host(for: .localModel)
          && OneMemoryPages().sshHost == MachineRegistry.host(for: .localModel), "one-memory's default host comes from Settings → 컴퓨터")

    let pass = "Hunter2" + "pass"
    check(SecretText.cutUserPasswords("curl -u alex:\(pass) https://x") == "curl -u alex:\(SecretText.mark) https://x"
          && SecretText.cutUserPasswords("curl --proxy-user a:\(pass)9 x") == "curl --proxy-user a:\(SecretText.mark) x"
          && SecretText.cutUserPasswords("ls -la") == "ls -la", "secret home: cutUserPasswords cuts the password, keeps the name")
    check(SecretText.redactNamed("비밀번호는 숫자 4821이야") == "비밀번호는 숫자 [가림]이야"
          && SecretText.redactNamed("DB_PASSWORD=1234") == "DB_PASSWORD=[가림]"
          && SecretText.redactNamed("회의는 3시") == "회의는 3시", "secret home: redactNamed cuts a value after a secret's name")
    check(SignalGroups.normalize("auth failed with ghp_ABCDEF123") == "auth failed with <키>",
          "secret home: the fingerprint key prefixes still become <키>")
    check(SecretLabelRule.violates("PIN: 0000") && SecretLabelRule.violates("비밀번호는 1234") && !SecretLabelRule.violates("회의 3시"),
          "secret home: a short value after a secret label is refused")
    func matches(_ pattern: String, _ text: String) -> Bool {
        (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
    check(matches(SecretText.bareLabelPattern, "password:") && !matches(SecretText.bareLabelPattern, "password: x"),
          "secret home: a bare label waits for the next line")
    check(matches(SecretText.valueOnNextLinePattern, "api_token: ") && !matches(SecretText.valueOnNextLinePattern, "token: abc"),
          "secret home: a credential name with nothing after it is seen")
    check(CallRecap.holdsSecretField("DB_PASSWORD=4827") && !CallRecap.holdsSecretField("회의는 3시"),
          "secret home: a secret-named field is held back")
    let keyBody = "/" + String(repeating: "xK9q", count: 11) + "Zw="
    check(CallRecap.holdsSecret("키는 \(keyBody) 야") && !CallRecap.holdsSecret("커밋 b9dc73f5, 주차는 지하 3층"),
          "secret home: a 44+ base64 key body is held, a short commit id is not")
    check(matches(SecretText.cutKeyTailPattern, "배포 키는 abcd1234wxyz…") && !matches(SecretText.cutKeyTailPattern, "회의 메모는 길어서…")
          && !matches(SecretText.cutKeyTailPattern, "abcd1234wxyz… 다음"), "secret home: a summary cut inside a key-like run is seen")
    check(matches(SecretText.keyNamePattern, "API key") && !matches(SecretText.keyNamePattern, "제목"),
          "secret home: a field label that names a key")
    check(CrossReview.credentialText("+  \"auth\": \"abcdefgh1234\"") && !CrossReview.credentialText("+  \"name\": \"abcdefgh1234\""),
          "secret home: a login stored as a config value in a diff is seen")
}
