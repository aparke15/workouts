import Foundation

/// The ECMAScript number conversions behind the web's file formats:
/// spreadsheet cells (src/import) and the CSV export (src/domain/stats.ts).
public enum JSNumber {
    /// `String(n)`: Number::toString with the shortest round-trip digits.
    public static func string(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value == 0 { return "0" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        // Swift also prints the shortest digits that round-trip, only in a
        // different layout ("1e-07", "1e+16", "100.0"). Read them back out.
        let text = "\(value.magnitude)"
        var mantissa = Substring(text)
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = text[..<e]
            exponent = Int(text[text.index(after: e)...]) ?? 0
        }
        let parts = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        let whole = parts.first ?? ""
        let fraction = parts.count > 1 ? parts[1] : ""
        var digits = Array(whole + fraction)
        var point = whole.count + exponent
        while digits.count > 1, digits.first == "0" {
            digits.removeFirst()
            point -= 1
        }
        while digits.count > 1, digits.last == "0" { digits.removeLast() }
        let s = String(digits)
        let k = digits.count
        let n = point
        let sign = value < 0 ? "-" : ""
        if k <= n && n <= 21 { return sign + s + String(repeating: "0", count: n - k) }
        if 0 < n && n <= 21 {
            let cut = s.index(s.startIndex, offsetBy: n)
            return sign + String(s[..<cut]) + "." + String(s[cut...])
        }
        if -6 < n && n <= 0 { return sign + "0." + String(repeating: "0", count: -n) + s }
        let e = n - 1
        let tail = (e < 0 ? "e-" : "e+") + String(e.magnitude)
        if k == 1 { return sign + s + tail }
        return sign + String(s.prefix(1)) + "." + String(s.dropFirst()) + tail
    }

    /// `Number(text)` for a string: whitespace trimmed, empty is 0, else the whole text or NaN.
    public static func number(_ text: String) -> Double {
        let t = webTrimmed(text)
        if t.isEmpty { return 0 }
        if t.wholeMatch(of: /[+-]?Infinity/) != nil { return t.hasPrefix("-") ? -.infinity : .infinity }
        if t.wholeMatch(of: /[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?/) != nil {
            return Double(t) ?? .nan
        }
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] {
            let lower = t.lowercased()
            guard lower.hasPrefix(prefix), lower.count > 2 else { continue }
            var result = 0.0
            for ch in lower.dropFirst(2) {
                guard let digit = ch.hexDigitValue, digit < radix else { return .nan }
                result = result * Double(radix) + Double(digit)
            }
            return result
        }
        return .nan
    }

    /// `parseFloat(text)`: the longest decimal prefix after leading whitespace, else NaN.
    public static func parseFloat(_ text: String) -> Double {
        let t = webTrimmed(text, trailing: false)
        guard let match = t.prefixMatch(of: /[+-]?(Infinity|([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?)/)
        else { return .nan }
        let token = String(match.output.0)
        if token.hasSuffix("Infinity") { return token.hasPrefix("-") ? -.infinity : .infinity }
        return Double(token) ?? .nan
    }

    /// `String.prototype.trim`, which uses the ECMAScript whitespace set.
    public static func webTrimmed(_ text: String, leading: Bool = true, trailing: Bool = true) -> String {
        let scalars = Array(text.unicodeScalars)
        var lo = 0, hi = scalars.count
        if leading { while lo < hi, isWebWhitespace(scalars[lo].value) { lo += 1 } }
        if trailing { while hi > lo, isWebWhitespace(scalars[hi - 1].value) { hi -= 1 } }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[lo..<hi])
        return String(view)
    }
}
