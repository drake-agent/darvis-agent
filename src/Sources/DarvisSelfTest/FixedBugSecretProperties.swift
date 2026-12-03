import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension PropertyGen {
    mutating func credential() -> (token: String, value: String) {
        func run(_ length: ClosedRange<Int>, _ letters: String) -> String {
            let pool = Array(letters)
            return String(list(length) { $0.pick(pool) })
        }
        let alnum = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        switch int(0...9) {
        case 0: let value = pick(["sk-", "ghp_", "gho_", "xoxb-"]) + run(16...40, alnum); return (value, value)
        case 1: let value = "xai-" + run(16...40, alnum); return (value, value)
        case 2: let value = "hf_" + run(34...40, alnum); return (value, value)
        case 3: let value = run(16...40, alnum); return ("Bearer " + value, value)
        case 4: let value = pick(["AKIA", "ASIA"]) + run(16...16, "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"); return (value, value)
        case 5:
            let value = run(8...30, alnum) + run(1...3, "0123456789")
            return (pick(["password", "api_key", "access_token", "인증키"]) + pick(["=", ": ", " = "]) + value, value)
        case 6:
            let value = "eyJ" + run(6...20, alnum) + "." + run(6...20, alnum) + "." + run(6...20, alnum)
            return (value, value)
        case 7:
            let value = run(8...24, alnum) + "9"
            return ("https://" + run(3...8, "abcdefgh") + ":" + value + "@" + run(3...10, "abcdefgh") + ".example/x", value)
        case 8:
            let value = run(10...30, alnum) + "7"
            return (pick(["API_TOKEN", "client_secret", "db.password"]) + pick(["=", "=\"", ": '"]) + value, value)
        default:
            let value = "github_pat_" + run(22...40, alnum)
            return (value, value)
        }
    }

    mutating func textHolding(_ token: String, hostile: Bool) -> String {
        let before = hostile ? text(0...20) : prose(0...6)
        let after = hostile ? text(0...20) : prose(0...6)
        return before + pick([" ", "\n", "\t", " \n", "키는"]) + token + pick([" ", "\n", "요", "\r\n"]) + after
    }
}

extension SelfTest {
    static func secretCutProperties(_ failures: inout [String]) {
        forAll("a cut credential leaves no trace of its value, in prose or hostile text", &failures) { generator in
            let (token, value) = generator.credential()
            let text = generator.textHolding(token, hostile: generator.bool())
            let cut = SecretText.scrub(text)
            return cut.contains(value) || SecretText.containsCredentials(cut) ? text : nil
        }
        forAll("cutting credentials twice changes nothing more than cutting once", &failures) { generator in
            let text = generator.bool(0.7) ? generator.textHolding(generator.credential().token, hostile: true) : generator.text(0...60)
            let once = SecretText.scrub(text)
            return SecretText.scrub(once) == once ? nil : text
        }
        forAll("a command keeps no credential flag value, and a second command cut changes nothing", &failures) { generator in
            let value = generator.word(6...20) + "1"
            let flag = generator.pick(["--token", "--password", "'--api-key'", "--client_secret"])
            let command = generator.prose(0...3) + " tool " + flag + generator.pick(["=", " ", "\t", " \\\n  "]) + value
                + generator.pick(["", " --verbose", "\n echo done"])
            let once = SecretText.scrubCommand(command)
            return once.contains(value) || SecretText.scrubCommand(once) != once ? command : nil
        }
        forAll("plain prose and snake_case names are never cut or judged secret", &failures) { generator in
            let names = ["hf_hub_download", "sk_learn", "token_count", "password_hint", "api_key_name"]
            let text = generator.prose(0...14) + (generator.bool() ? " " + generator.pick(names) : "")
            return SecretText.scrub(text) == text && !SecretText.isSecret(text) ? nil : text
        }
        forAll("a coding send is refused the same whatever its line endings, and for a secret in any field", &failures) { generator in
            let (token, _) = generator.credential()
            let holds = generator.bool()
            var fields = generator.list(1...4) { $0.prose(0...5) + $0.pick(["", "\n", "\n\n"]) + $0.prose(0...5) }
            if holds { fields[generator.int(0...fields.count - 1)] += " " + token }
            let crlf = fields.map { $0.replacingOccurrences(of: "\n", with: "\r\n") }
            let plain = SecretText.refusesCodingSend(fields[0], paths: Array(fields.dropFirst()))
            let windows = SecretText.refusesCodingSend(crlf[0], paths: Array(crlf.dropFirst()))
            return plain == windows && plain == holds ? nil : fields.joined(separator: " | ")
        }
        forAll("text bound for xAI never carries any piece of a secret, whatever the cut length", &failures) { generator in
            let (token, value) = generator.credential()
            let text = generator.textHolding(token, hostile: false)
            let sent = XAIRealtimeAPI.bounded(text, limit: generator.int(1...120))
            let piece = String(value.prefix(10))
            return sent == XAIRealtimeAPI.heldText && !sent.contains(piece) ? nil : text
        }
        forAll("an xAI frame holds no secret at any depth, and audio passes through unchanged", &failures) { generator in
            let (token, value) = generator.credential()
            let audio = generator.word(20...40)
            let nested: [String: Any] = ["item": ["content": [["text": generator.prose(0...3) + " " + token]]], "plain": generator.prose(1...4)]
            let frame = XAIRealtimeAPI.frame(["type": "input_audio_buffer.append", "audio": audio, "extra": nested])
            return !frame.contains(value) && frame.contains(audio) ? nil : token
        }
        forAll("a credential in a missed turn never reaches the catch-up block", &failures) { generator in
            let (token, value) = generator.credential()
            let pairs = generator.list(1...5) { ($0.prose(0...8), $0.prose(0...8)) }
            var holding = pairs
            let index = generator.int(0...holding.count - 1)
            holding[index].0 += " " + token
            let block = ConversationCatchUp.capped(holding.map { (user: $0.0, answer: $0.1) })
            return block.messages.contains { $0.text.contains(value) } ? token : nil
        }
    }
}
