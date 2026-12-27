import Foundation

/// Editable weights have no grouping or display rounding.
public enum WeightEntry {
    public static func format(_ number: Double, locale: Locale = .current) -> String {
        String(number).replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    public static func parse(_ text: String, locale: Locale = .current) -> Double? {
        let normalized = text.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), (0...Double(Limits.value)).contains(value) else { return nil }
        return value
    }
}
