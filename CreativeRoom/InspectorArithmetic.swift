import Foundation

/// Numeric inputs accept decimal commas, parentheses and the four arithmetic operations.
enum InspectorArithmetic {
    static func value(_ input: String) -> Double? {
        guard input.count <= 256 else { return nil }
        var parser = Parser(tokens: Array(input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-")))
        guard let value = parser.sum(), parser.end, value.isFinite else { return nil }
        return value
    }

    static func relativeDelta(_ input: String) -> Double? {
        let text = input.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("-=") { return value(String(text.dropFirst(2))).map { -$0 } }
        if text.hasPrefix("+=") { return value(String(text.dropFirst(2))) }
        return text.hasPrefix("+") ? value(String(text.dropFirst())) : nil
    }

    private struct Parser {
        let tokens: [Character]
        var i = 0
        mutating func spaces() { while i < tokens.count && tokens[i].isWhitespace { i += 1 } }
        var end: Bool { mutating get { spaces(); return i == tokens.count } }
        mutating func take(_ token: Character) -> Bool {
            spaces()
            guard i < tokens.count, tokens[i] == token else { return false }
            i += 1
            return true
        }
        mutating func sum() -> Double? {
            guard var n = product() else { return nil }
            while true {
                if take("+") { guard let r = product() else { return nil }; n += r }
                else if take("-") { guard let r = product() else { return nil }; n -= r }
                else { return n }
            }
        }
        mutating func product() -> Double? {
            guard var n = atom() else { return nil }
            while true {
                if take("*") { guard let r = atom() else { return nil }; n *= r }
                else if take("/") { guard let r = atom(), r != 0 else { return nil }; n /= r }
                else { return n }
            }
        }
        mutating func atom() -> Double? {
            if take("-") { return atom().map { -$0 } }
            if take("+") { return atom() }
            if take("(") { guard let n = sum(), take(")") else { return nil }; return n }
            let start = i
            while i < tokens.count && (tokens[i].isNumber || tokens[i] == ".") { i += 1 }
            return Double(String(tokens[start..<i]))
        }
    }
}
