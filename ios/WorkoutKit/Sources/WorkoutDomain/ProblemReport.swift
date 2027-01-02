import Foundation

extension LibraryEntry {
    /// An approved shared exercise that someone else suggested: the only kind with text a
    /// stranger wrote (web `canReport`).
    public var canReport: Bool { shared.map { !$0.pending && !$0.mine } ?? false }
}

/// The link that starts an email to us (web `reportUrl` in src/domain/report.ts). About a shared
/// exercise, it names the exercise and its id. Otherwise it carries nothing from the app.
public enum ProblemReport {
    public static func url(about entry: LibraryEntry? = nil) -> URL? {
        var body = "what happened:\n\n"
        if let entry {
            var about = "exercise: \(entry.name)\n"
            if let id = entry.shared?.id, id.wholeMatch(of: /[A-Za-z0-9-]+/) != nil { about += "library id: \(id)\n" }
            body = about + "\n" + body
        }
        return URL(string: "mailto:support@integratedsoftware.dev?subject=\(encoded("workout guy: report a problem"))&body=\(encoded(body))")
    }

    // What JavaScript's encodeURIComponent leaves alone, so both apps make the same link.
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }
}
