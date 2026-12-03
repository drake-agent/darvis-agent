import Foundation

public struct CalculationResult: Sendable, Equatable {
    public let expression: String
    public let value: String
    public let approximate: Bool
    public var text: String {
        "\(expression) \(approximate ? "≈" : "=") \(value)\n\nMac의 Darvis에서 계산했어요."
        + (approximate ? " 소수점 12자리까지 반올림했어요." : "")
    }
}

public enum CalculationCommand {
    public static func parse(_ prompt: String) throws -> CalculationResult? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.range(of: #"^계산기(?:에서|로|에)"#, options: .regularExpression) != nil {
            throw DarvisError.unsupported("계산기는 두 숫자 사칙연산만 · 괄호 식은 앱 이름 빼고 말하기")
        }
        let start = #"^(?:calculate\s+|계산해\s*(?:줘|주세요)?\s+)"#
        let end = #"\s+(?:계산해\s*(?:줘|주세요)?|얼마야)[.!?]?$"#
        let explicit = text.range(of: start, options: .regularExpression) != nil || text.range(of: end, options: .regularExpression) != nil
        let arithmetic = text.range(of: #"^[+−\-.(0-9].*(?:[+*/×÷−-]|더하기|빼기|곱하기|나누기)"#, options: .regularExpression) != nil
        guard explicit || arithmetic else { return nil }
        let onlyAsksPrice = text.range(of: start, options: .regularExpression) == nil
            && text.range(of: #"\s+얼마야[.!?]?$"#, options: .regularExpression) != nil
        if onlyAsksPrice && !arithmetic
            && text.range(of: #"[0-9].*(?:[+*/×÷−-]|더하기|빼기|곱하기|나누기)|(?:[+*/×÷−-]|더하기|빼기|곱하기|나누기).*[0-9]"#, options: .regularExpression) == nil {
            return nil
        }
        let marked = text.range(of: start, options: .regularExpression) != nil
            || text.range(of: #"\s+계산해\s*(?:줘|주세요)?[.!?]?$"#, options: .regularExpression) != nil
        do { return try evaluate(text, start: start, end: end) }
        catch { if marked { throw error }; return nil }
    }

    private static func evaluate(_ prompt: String, start: String, end: String) throws -> CalculationResult {
        var text = prompt
        guard text.count <= 512, text.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid }
        text = text.replacingOccurrences(of: start, with: "", options: .regularExpression)
            .replacingOccurrences(of: end, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?:은|는)?\?$"#, with: "", options: .regularExpression)
        for (word, symbol) in [("더하기", "+"), ("빼기", "-"), ("곱하기", "*"), ("나누기", "/"), ("×", "*"), ("÷", "/"), ("−", "-")] {
            text = text.replacingOccurrences(of: word, with: symbol)
        }
        var parser = try ArithmeticParser(text)
        let decimal = try parser.evaluate()
        var original = decimal, rounded = Decimal()
        NSDecimalRound(&rounded, &original, 12, .plain)
        let value = NSDecimalNumber(decimal: rounded).stringValue
        return CalculationResult(expression: parser.expression, value: value, approximate: parser.lostPrecision || rounded != decimal)
    }

    fileprivate static var invalid: DarvisError {
        .unsupported("숫자·소수·괄호와 더하기·빼기·곱하기·나누기를 지원해요. ‘(12 + 3) / 5 계산해 줘’처럼 요청해 주세요.")
    }
}

private struct ArithmeticParser {
    private var tokens: [String] = []
    private var index = 0
    private(set) var lostPrecision = false
    var expression: String { tokens.joined(separator: " ") }

    init(_ text: String) throws {
        let chars = Array(text)
        var position = 0
        while position < chars.count {
            let char = chars[position]
            if char == " " { position += 1; continue }
            if "+-*/()".contains(char) { tokens.append(String(char)); position += 1 }
            else if char.isASCII && (char.isNumber || char == ".") {
                let start = position
                while position < chars.count, chars[position].isASCII, chars[position].isNumber || chars[position] == "." { position += 1 }
                let number = String(chars[start..<position])
                guard number.count <= 28, number.range(of: #"^(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)$"#, options: .regularExpression) != nil else { throw CalculationCommand.invalid }
                tokens.append(number)
            } else { throw CalculationCommand.invalid }
            guard tokens.count <= 128 else { throw CalculationCommand.invalid }
        }
    }

    mutating func evaluate() throws -> Decimal {
        let result = try sum(depth: 0)
        guard index == tokens.count, !result.isNaN else { throw CalculationCommand.invalid }
        return result
    }

    private mutating func sum(depth: Int) throws -> Decimal {
        var value = try product(depth: depth)
        while let token = peek, ["+", "-"].contains(token) {
            index += 1
            value = try operate(value, try product(depth: depth), token)
        }
        return value
    }

    private mutating func product(depth: Int) throws -> Decimal {
        var value = try atom(depth: depth)
        while let token = peek, ["*", "/"].contains(token) {
            index += 1
            value = try operate(value, try atom(depth: depth), token)
        }
        return value
    }

    private mutating func atom(depth: Int) throws -> Decimal {
        guard depth < 16, let token = peek else { throw CalculationCommand.invalid }
        index += 1
        if token == "+" { return try atom(depth: depth + 1) }
        if token == "-" { return -(try atom(depth: depth + 1)) }
        if token == "(" {
            let value = try sum(depth: depth + 1)
            guard peek == ")" else { throw CalculationCommand.invalid }
            index += 1
            return value
        }
        guard let value = Decimal(string: token, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { throw CalculationCommand.invalid }
        return value
    }

    private var peek: String? { index < tokens.count ? tokens[index] : nil }

    private mutating func operate(_ lhs: Decimal, _ rhs: Decimal, _ operation: String) throws -> Decimal {
        var a = lhs, b = rhs, result = Decimal()
        let error: Decimal.CalculationError
        switch operation {
        case "+": error = NSDecimalAdd(&result, &a, &b, .plain)
        case "-": error = NSDecimalSubtract(&result, &a, &b, .plain)
        case "*": error = NSDecimalMultiply(&result, &a, &b, .plain)
        default:
            guard b != 0 else { throw DarvisError.unsupported("0으로 나눌 수 없어요.") } // copy:prompt
            error = NSDecimalDivide(&result, &a, &b, .plain)
        }
        guard error == .noError || error == .lossOfPrecision else {
            throw DarvisError.unsupported("계산할 수 있는 숫자 범위를 벗어났어요.") // copy:prompt
        }
        if error == .lossOfPrecision { lostPrecision = true }
        return result
    }
}
