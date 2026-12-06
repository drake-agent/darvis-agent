import Foundation

public enum SecretText {
    public static let mark = "[비밀 정보 뺌]"

    public static let patterns = [#"(?i)-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"#,
                        #"(?<=[A-Za-z0-9+.-])://[^\s:/?#@\[\]]{0,256}+:(?<v>[^\s/?#\[\]]{1,256})@"#,
                        #"(?<=[A-Za-z0-9+.-])%3[Aa]%2[Ff]%2[Ff](?:[A-Za-z0-9._~!$'()*+,;=-]|%(?!3[Aa]|40)[0-9A-Fa-f]{2}){0,128}+%3[Aa](?<v>(?:[A-Za-z0-9._~!$'()*+,;=-]|%(?!40)[0-9A-Fa-f]{2}){1,128}+)%40"#,
                        #"(?<![A-Za-z0-9_])(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-)[A-Za-z0-9_-]{12,}"#,
                        #"(?<![A-Za-z0-9_])xai-[A-Za-z0-9_-]{16,}"#,
                        #"hf_[A-Za-z0-9]{34,}"#,
                        #"(?i)(?<![A-Za-z0-9_])Bearer\s+[A-Za-z0-9._~+/-]{12,}=*"#,
                        #"\bBasic\s+(?=[A-Za-z0-9+/]{0,512}(?:[0-9+/]|[a-z][A-Z]))[A-Za-z0-9+/]{12,}={0,2}"#,
                        #"(?<![A-Za-z0-9_])eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}"#,
                        #"(?i)(?:api[_ -]?key|access[_ -]?token|refresh[_ -]?token|password|passwd|비밀번호|인증키|시크릿)\s*[=:]\s*(?<w>\S{6,})"#,
                        #"(?:비밀번호|인증키|시크릿|(?i:password))(?:는|은|가|이)?\s*['"“‘]?(?=[^\s'"”’]*[A-Za-z])(?=[^\s'"”’]*[0-9!@#$%^&*_\-])[A-Za-z0-9!@#$%^&*_\-.]{8,}"#,
                        #"(?<![A-Za-z0-9_])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_])"#,
                        #"(?i)(?:key|secret|token|password|passwd|pwd)(?:[_.-][A-Za-z0-9_.-]{0,48}+)?+['"]?+\s{0,8}+[=:]\s{0,8}+['"]?(?=[^\s'"A-Za-z0-9]{0,255}+[A-Za-z0-9])(?<w>[^\s'"]{6,256}+)"#,
                        #"hooks\.slack(?:-gov)?\.com\\?/(?:services|workflows|triggers)\\?/T[A-Z0-9]{6,32}\\?/[A-Za-z0-9]{6,32}\\?/[A-Za-z0-9]{16,64}"#,
                        #"discord(?:app)?\.com\\?/api\\?/(?:v[0-9]{1,2}\\?/)?webhooks\\?/[0-9]{15,22}\\?/[A-Za-z0-9_-]{40,128}"#]

    public static let expressions: [NSRegularExpression] = patterns.map { try! NSRegularExpression(pattern: $0) }

    private struct ScanHints {
        let utf8Count: Int
        let hasColon: Bool
        let hasEqual: Bool
        let hasAt: Bool
        let hasPercent: Bool
        let hasDash: Bool
        let hasUnderscore: Bool
        let hasSlash: Bool
        let hasDot: Bool
        let hasSpace: Bool
        let hasNonASCII: Bool

        init(_ text: String) {
            var count = 0
            var colon = false, equal = false, at = false, percent = false
            var dash = false, underscore = false, slash = false, dot = false
            var space = false, nonASCII = false
            for b in text.utf8 {
                count += 1
                if b >= 0x80 {
                    nonASCII = true; space = true
                } else {
                    switch b {
                    case 0x3A: colon = true
                    case 0x3D: equal = true
                    case 0x40: at = true
                    case 0x25: percent = true
                    case 0x2D: dash = true
                    case 0x5F: underscore = true
                    case 0x2F: slash = true
                    case 0x2E: dot = true
                    case 0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D: space = true
                    default: break
                    }
                }
            }
            self.utf8Count = count
            self.hasColon = colon; self.hasEqual = equal; self.hasAt = at; self.hasPercent = percent
            self.hasDash = dash; self.hasUnderscore = underscore; self.hasSlash = slash; self.hasDot = dot
            self.hasSpace = space; self.hasNonASCII = nonASCII
        }

        func mayMatch(pattern index: Int, in text: String) -> Bool {
            switch index {
            case 0: return hasDash && utf8Count >= 25
            case 1: return hasColon && hasSlash && hasAt && utf8Count >= 6
            case 2: return hasPercent && utf8Count >= 16
            case 3: return (hasDash || hasUnderscore) && utf8Count >= 15
            case 4: return hasDash && utf8Count >= 20 && text.contains("xai-")
            case 5: return hasUnderscore && utf8Count >= 37 && text.contains("hf_")
            case 6: return hasSpace && utf8Count >= 19
            case 7: return hasSpace && utf8Count >= 18 && text.contains("Basic")
            case 8: return hasDot && utf8Count >= 17 && text.contains("eyJ")
            case 9: return (hasEqual || hasColon) && utf8Count >= 10
            case 10: return utf8Count >= 11 && (hasNonASCII || text.contains("p") || text.contains("P"))
            case 11: return utf8Count >= 20 && (text.contains("AKIA") || text.contains("ASIA"))
            case 12: return (hasEqual || hasColon) && utf8Count >= 10
            case 13: return hasSlash && utf8Count >= 50 && text.contains("hooks.slack")
            case 14: return hasSlash && utf8Count >= 75 && text.contains("webhooks")
            default: return true
            }
        }
    }

    public static func containsCredentials(_ text: String) -> Bool {
        let hints = ScanHints(text)
        guard hints.utf8Count >= 6 else { return false }
        var nsRange: NSRange?
        for index in expressions.indices {
            guard hints.mayMatch(pattern: index, in: text) else { continue }
            let range = nsRange ?? NSRange(location: 0, length: (text as NSString).length)
            nsRange = range
            if expressions[index].firstMatch(in: text, range: range) != nil { return true }
        }
        return false
    }

    public static func isSecret(_ text: String) -> Bool {
        containsCredentials(text) || hasKeyBody(text)
    }

    public static let codingRefusal = "인증키·비밀번호로 보이는 내용 있음 · 지운 뒤 다시 보내기"

    public static func refusesCodingSend(_ text: String, paths: [String] = []) -> Bool {
        func lines(_ value: String) -> String {
            value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        let fields = [text] + paths
        let judged = fields.map(lines) + [lines(fields.joined(separator: "\n")), fields.map(lines).joined(separator: "\n")]
        return judged.contains { containsCredentials($0) || scrub($0) != $0 }
    }

    public static let privateKeyExpression = try! NSRegularExpression(
        pattern: #"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----|$)"#)

    private enum Cut { case value, valueRun, run }
    private static let cuts: [Cut] = [.run] + patterns.map { $0.contains("(?<v>") ? .value : $0.contains("(?<w>") ? .valueRun : .run }

    public static func redact(_ text: String) -> (text: String, removed: Int) {
        var result = text
        var removed = 0
        var hints = ScanHints(result)
        guard hints.utf8Count >= 6 else { return (result, 0) }
        let whitespace = CharacterSet.whitespacesAndNewlines
        let allExpressions = [privateKeyExpression] + expressions
        for (slot, (expression, cut)) in zip(allExpressions, cuts).enumerated() {
            let patternIndex = slot == 0 ? 0 : slot - 1
            guard hints.mayMatch(pattern: patternIndex, in: result) else { continue }
            while removed < 10_000 {
                let source = result as NSString
                let matches = expression.matches(in: result, range: NSRange(location: 0, length: source.length)).filter { $0.range.length > 0 }
                guard !matches.isEmpty else { break }
                let units = Array(result.utf16)
                func isSpace(_ index: Int) -> Bool { Unicode.Scalar(units[index]).map(whitespace.contains) ?? false }
                var spans: [NSRange] = []
                for found in matches {
                    if cut != .run {
                        let value = found.range(withName: cut == .value ? "v" : "w")
                        guard value.location != NSNotFound, value.length > 0 else { continue }
                        let lastEnd = spans.last.map { $0.location + $0.length } ?? 0
                        let overlaps = value.location < lastEnd
                        var upper = max(value.location + value.length, overlaps ? lastEnd : 0)
                        if cut == .valueRun {
                            let before = value.location > 0 ? units[value.location - 1] : 0
                            let first = units[value.location]
                            let quote: UInt16? = before == 0x22 || before == 0x27 ? before : first == 0x22 || first == 0x27 ? first : nil
                            if let quote {
                                var index = max(value.location + (before == quote ? 0 : 1), overlaps ? lastEnd : 0)
                                while index < units.count, units[index] != quote, units[index] != 0x0A { index += units[index] == 0x5C ? 2 : 1 }
                                index = min(index, units.count)
                                let closes = before != quote && index < units.count && units[index] == quote
                                upper = max(upper, closes ? index + 1 : index)
                            } else {
                                while upper < units.count, !isSpace(upper) { upper += 1 }
                            }
                        }
                        if overlaps, let last = spans.last {
                            spans[spans.count - 1] = NSRange(location: last.location, length: upper - last.location)
                        } else {
                            spans.append(NSRange(location: value.location, length: upper - value.location))
                        }
                        continue
                    }
                    let match = found.range
                    let end = match.location + match.length
                    if let last = spans.last, match.location < last.location + last.length {
                        var upper = max(end, last.location + last.length)
                        while upper < units.count, !isSpace(upper) { upper += 1 }
                        spans[spans.count - 1] = NSRange(location: last.location, length: upper - last.location)
                        continue
                    }
                    let floor = spans.last.map { $0.location + $0.length } ?? 0
                    var lower = match.location, upper = end
                    while lower > floor, !isSpace(lower - 1) { lower -= 1 }
                    while upper < units.count, !isSpace(upper) { upper += 1 }
                    if let last = spans.last, lower <= last.location + last.length {
                        spans[spans.count - 1] = NSRange(location: last.location, length: upper - last.location)
                    } else {
                        spans.append(NSRange(location: lower, length: upper - lower))
                    }
                }
                guard !spans.isEmpty else { break }
                let replaced = NSMutableString(string: source)
                for span in spans.reversed() { replaced.replaceCharacters(in: span, with: mark) }
                result = replaced as String
                removed += spans.count
                hints = ScanHints(result)
            }
        }
        return (result, removed)
    }

    private static let keyBodyTrimSet = CharacterSet(charactersIn: " \t\r│┃║|")

    @inline(__always)
    private static func isKeyBodyTrimScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x20, 0x09, 0x0D, 0x7C, 0x2502, 0x2503, 0x2551: return true
        default: return false
        }
    }

    private static func keyBodyCore(_ line: Substring) -> Substring {
        var lo = line.unicodeScalars.startIndex
        var hi = line.unicodeScalars.endIndex
        while lo < hi, isKeyBodyTrimScalar(line.unicodeScalars[lo]) {
            lo = line.unicodeScalars.index(after: lo)
        }
        while hi > lo {
            let prev = line.unicodeScalars.index(before: hi)
            if isKeyBodyTrimScalar(line.unicodeScalars[prev]) { hi = prev } else { break }
        }
        return Substring(line.unicodeScalars[lo..<hi])
    }

    private static func isKeyBodyBase64(_ value: Substring) -> Bool {
        let utf8 = value.utf8
        guard !utf8.isEmpty else { return false }
        var allHex = true
        for b in utf8 {
            let isDigit = b >= 0x30 && b <= 0x39
            let isUpperHex = b >= 0x41 && b <= 0x46
            let isLowerHex = b >= 0x61 && b <= 0x66
            if isDigit || isUpperHex || isLowerHex { continue }
            allHex = false
            let isLetter = (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
            if isLetter || b == 0x2B || b == 0x2F || b == 0x3D { continue }
            return false
        }
        return !allHex
    }

    private static func isKeyBodySeed(_ value: Substring) -> Bool {
        let len = value.utf8.count
        if len >= 44, isKeyBodyBase64(value) { return true }
        return len >= 16 && value.contains("-----END") && value.uppercased().contains("KEY-----")
    }

    private static func utf8Lines(_ text: String) -> [Substring] {
        let utf8 = text.utf8
        var lines: [Substring] = []
        var start = utf8.startIndex
        var idx = start
        while idx < utf8.endIndex {
            if utf8[idx] == 0x0A {
                lines.append(Substring(utf8[start..<idx]))
                idx = utf8.index(after: idx)
                start = idx
            } else {
                idx = utf8.index(after: idx)
            }
        }
        lines.append(Substring(utf8[start..<utf8.endIndex]))
        return lines
    }

    static func hasKeyBody(_ text: String) -> Bool {
        guard text.utf8.count >= 16 else { return false }
        let utf8 = text.utf8
        var start = utf8.startIndex
        var idx = start
        while idx < utf8.endIndex {
            if utf8[idx] == 0x0A {
                if isKeyBodySeed(keyBodyCore(Substring(utf8[start..<idx]))) { return true }
                idx = utf8.index(after: idx)
                start = idx
            } else {
                idx = utf8.index(after: idx)
            }
        }
        return isKeyBodySeed(keyBodyCore(Substring(utf8[start..<utf8.endIndex])))
    }

    public static func cutKeyBodies(_ text: String) -> String {
        guard text.utf8.count >= 16 else { return text }
        let lines = utf8Lines(text)
        var cut = [Bool](repeating: false, count: lines.count)
        var candidate = [Bool](repeating: false, count: lines.count)
        var anyCut = false
        for index in lines.indices {
            let value = keyBodyCore(lines[index])
            if isKeyBodySeed(value) {
                cut[index] = true
                anyCut = true
            } else if value.utf8.count >= 8, isKeyBodyBase64(value) {
                candidate[index] = true
            }
        }
        guard anyCut else { return text }
        if lines.count > 1 {
            for index in 1..<lines.count where !cut[index] && candidate[index] && cut[index - 1] {
                cut[index] = true
            }
            for index in stride(from: lines.count - 2, through: 0, by: -1) where !cut[index] && candidate[index] && cut[index + 1] {
                cut[index] = true
            }
        }
        var output: [Substring] = []
        output.reserveCapacity(lines.count)
        let markSlice = Substring(mark)
        var lastWasMark = false
        for index in lines.indices {
            if cut[index] {
                if !lastWasMark { output.append(markSlice); lastWasMark = true }
            } else {
                output.append(lines[index])
                lastWasMark = false
            }
        }
        return output.joined(separator: "\n")
    }

    public static func scrub(_ text: String) -> String { cutKeyBodies(redact(text).text) }

    static let commandFlag = try! NSRegularExpression(pattern:
        #"(?i)(?<![A-Za-z0-9_-])(['"]?+)--(?:token|api[-_]?key|access[-_]token|auth[-_]token|password|passwd|secret|client[-_]secret)\1(?:=|(?:[ \t]++|\\\r?+\n)++)(?!\[비밀 정보 뺌\][ \t]*+(?:\r|\n|\z))(?<s>[^\r\n])"#)

    public static let commandFlagInCode =
        #"(?i)((?<![A-Za-z0-9_-])['"]?+--(?:token|api[-_]?key|access[-_]token|auth[-_]token|password|passwd|secret|client[-_]secret)['"]?+)(?:(?:\h*+`++)++\h*+|\h++)(?=[^\s`])"#

    public static func scrubCommand(_ text: String) -> String {
        let scrubbed = text
        let units = Array(scrubbed.utf16)
        var spans: [NSRange] = []
        for found in commandFlag.matches(in: scrubbed, range: NSRange(location: 0, length: units.count)) {
            let first = found.range(withName: "s").location
            guard first != NSNotFound, first >= (spans.last.map { $0.location + $0.length } ?? 0) else { continue }
            var end = first
            while end < units.count {
                if units[end] == 0x0A {
                    var back = end - 1
                    if back >= first, units[back] == 0x0D { back -= 1 }
                    var run = 0
                    while back >= first, units[back] == 0x5C { run += 1; back -= 1 }
                    if run % 2 == 1 { end += 1; continue }
                    break
                }
                end += 1
            }
            if end > first, units[end - 1] == 0x0D { end -= 1 }
            spans.append(NSRange(location: first, length: end - first))
        }
        let result = NSMutableString(string: scrubbed)
        for span in spans.reversed() { result.replaceCharacters(in: span, with: mark) }
        return scrub(result as String)
    }

    public static func forStore(_ record: TaskRecord) -> TaskRecord {
        var copy = record
        if record.status == .failed, record.error == codingRefusal {
            func cut(_ text: String) -> String { scrub(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")) }
            copy.prompt = cut(record.prompt)
            copy.messages = record.messages.map { var message = $0; message.text = cut($0.text); return message }
            copy.codexPrompt = record.codexPrompt.map { var draft = $0; draft.original = cut($0.original); draft.text = cut($0.text); return draft }
            copy.attachments = record.attachments?.map { var picture = $0; picture.path = cut($0.path); return picture }
            copy.brief = record.brief.map { var brief = $0; brief.text = cut($0.text); brief.original = cut($0.original); return brief }
            copy.title = String(BotAssignment.withoutPreamble(copy.codexPrompt?.original ?? copy.prompt).prefix(48))
        }
        copy.pendingApproval = record.pendingApproval.map(approval)
        if let history = record.approvalHistory {
            copy.approvalHistory = history.map(exchange)
        }
        return copy
    }

    private static func exchange(_ item: CodexApprovalExchange) -> CodexApprovalExchange {
        var copy = item
        copy.approval = approval(item.approval)
        copy.note = item.note.map(scrub)
        return copy
    }

    private static func approval(_ item: CodexApprovalRequest) -> CodexApprovalRequest {
        var copy = item
        copy.command = item.command.map(scrub)
        copy.cwd = item.cwd.map(scrub)
        copy.reason = item.reason.map(scrub)
        copy.files = item.files.map(file)
        return copy
    }

    private static func file(_ item: CodexFileChange) -> CodexFileChange {
        var copy = item
        copy.path = scrub(item.path)
        copy.diff = scrub(item.diff)
        copy.movePath = item.movePath.map(scrub)
        return copy
    }

    private static let userPasswordRegex = try! NSRegularExpression(
        pattern: #"(?s)(?:^|\s)(?:--(?:proxy-)?user(?:=|\s+)|-[uU]\s*)((?:[^\s'"\\]|\\(?:.|$)|'[^']*(?:'|$)|"(?:[^"\\]|\\(?:.|$))*(?:"|$))+)"#)

    package static func cutUserPasswords(_ text: String) -> String {
        guard text.utf8.contains(0x3A), text.utf8.contains(0x2D) else { return text }
        let result = NSMutableString(string: text)
        let mark = SecretText.mark
        for match in userPasswordRegex.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
            let value = match.range(at: 1), colon = result.range(of: ":", range: value)
            let afterColon = NSMaxRange(colon)
            guard colon.location != NSNotFound, afterColon < NSMaxRange(value) else { continue }
            if result.substring(from: afterColon).hasPrefix(mark) { continue }
            result.replaceCharacters(in: NSRange(location: afterColon, length: NSMaxRange(value) - afterColon), with: mark)
        }
        return result as String
    }

    package static func redactNamed(_ text: String) -> String {
        let name = #"(?i)(?:[A-Za-z_]*(?:password|passwd|pwd|secret|api[_-]?key|private[_-]?key)[A-Za-z_]*|비밀번호|암호|인증키|시크릿)"#
        guard let named = text.range(of: name, options: .regularExpression) else { return text }
        let head = String(text[..<named.upperBound]), tail = String(text[named.upperBound...])
        return head + tail.replacingOccurrences(of: #"[0-9]+|[A-Za-z0-9_!@#$%^&*+\-]*[0-9!@#$%^&*][A-Za-z0-9_!@#$%^&*+\-]*|(?<=[:=]\s?)\S+"#,
                                                with: "[가림]", options: .regularExpression)
    }

    package static let keyPrefixPattern = #"\b(?:sk|pk|rk|ghp|gho|ghs|ghu|github_pat|xox[abpr]|AKIA|AIza|glpat)[-_A-Za-z0-9]{6,}"#

    package static let labelValuePattern =
        #"(?i)(?:비밀\s?번호|암호|패스워드|핀\s?번호|인증\s?번호|시크릿|인증키|(?<![a-z])(?:password|passwd|pwd|pin|otp|api[ _-]?key|apikey|token|secret)(?![a-z]))\s*(?:[:=：]|는|은)\s*\S"#

    package static let bareLabelPattern =
        #"(?i)(?:비밀\s?번호|암호|패스워드|핀\s?번호|인증\s?번호|시크릿|인증키|(?<![a-z])(?:password|passwd|pwd|pin|otp|api[ _-]?key|apikey|token|secret)(?![a-z]))\s*[:=：]\s*$"#

    package static let valueOnNextLinePattern = #"(?i)(?:key|secret|token|password|passwd|pwd|비밀번호|인증키|시크릿)['"]?\s*[:=]\s*['"]?\s*$"#

    package static let fieldNamePattern = #"(?i)(?:(?<![a-z0-9_.\-])[a-z0-9_.\-]*(?:password|passwd|pwd|secret|token|key)|\bpass(?![a-z0-9_.\-])|(?:비밀번호|암호|인증키|토큰|시크릿)(?:은|는|이|가)?)"#

    package static let base64RunPattern = #"[A-Za-z0-9+/]+=*"#

    package static let cutKeyTailPattern = #"[A-Za-z0-9_+/=\-]{8,}…$"#

    package static let keyNamePattern = #"(?i)key|secret|token|passw(or)?d|pwd|credential|비밀번호|인증키|시크릿|토큰"#

    package static let configCredentialPattern = #"(?im)^[-+ ].*("(auth|identitytoken|password|passwd|secret|token|api[_-]?key|access[_-]?key)"\s*:\s*"[^"\s]{8,}"|_auth(token)?\s*=\s*\S{8,})"#
}
