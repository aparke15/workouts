import Foundation
import WorkoutDomain

/// This account's copy of the shared exercise library, and its suggestions
/// not yet sent (web src/db/library.ts). Both belong to the account, so they
/// survive a space switch and go when it signs out. Signed out there is
/// neither. Everything is checked again on the way out. Saving them never
/// raises the shown space's version.
extension StoreCommand {
    static let maxWaitingSuggestions = 50

    /// Approved exercises, and this account's own that wait for review.
    public func sharedEntries() throws -> [LibraryEntry] {
        try library(.entries).compactMap(SharedLibrary.parse)
    }

    /// Oldest first.
    public func waitingSuggestions() throws -> [LibrarySuggestion] {
        try library(.outbox).compactMap { LibrarySuggestion($0) }
    }

    public func sharedLibraryFetchedAt() throws -> Int64? {
        try db.first("SELECT fetched_at FROM shared_library WHERE owner = ?", [owner]) { $0.optionalInteger(0) } ?? nil
    }

    /// Queue a suggestion. It shows here at once, waiting for review. A later
    /// one with the same name replaces it. Signed out, nothing is kept.
    public func queueSuggestion(_ suggestion: LibrarySuggestion) throws {
        guard case .account = space.owner else { return }
        let others = try waitingSuggestions().filter { $0.key != suggestion.key }
        try save(.outbox, (others + [suggestion]).suffix(Self.maxWaitingSuggestions).map(\.recordValue))
        let shown = try sharedEntries()
        guard !shown.contains(where: { ExerciseLibrary.key($0.name) == suggestion.key }) else { return }
        try save(.entries, (shown + [suggestion.local]).compactMap(SharedLibrary.recordValue))
    }

    /// The server has this one or refused it. One queued again meanwhile stays.
    public func removeSuggestion(_ suggestion: LibrarySuggestion) throws {
        let waiting = try waitingSuggestions(), left = waiting.filter { $0 != suggestion }
        if left.count != waiting.count { try save(.outbox, left.map(\.recordValue)) }
    }

    /// Replace the saved copy with the server's list. Suggestions it doesn't
    /// have yet stay visible.
    public func storeSharedLibrary(_ list: [LibraryEntry], at time: Int64) throws {
        guard case .account = space.owner else { return }
        let all = SharedLibrary.combine(list, waiting: try waitingSuggestions())
        try save(.entries, all.compactMap(SharedLibrary.recordValue))
        try db.apart {
            try db.execute("UPDATE shared_library SET fetched_at = ? WHERE owner = ?", [.integer(time), owner])
        }
    }

    private var owner: Value { .text(space.owner.namespace) }

    // An unreadable copy counts as empty, as on web. The next sync replaces it.
    private func library(_ column: LibraryColumn) throws -> [RecordValue] {
        let text = try db.first(column.read, [owner]) { $0.text(0) } ?? nil
        return text.flatMap { try? RecordValue(json: Data($0.utf8)) }?.elements ?? []
    }

    private func save(_ column: LibraryColumn, _ rows: [RecordValue]) throws {
        let text = String(decoding: try RecordValue.array(rows).jsonData(), as: UTF8.self)
        try db.apart { try db.execute(column.write, [owner, .text(text)]) }
    }
}

private enum LibraryColumn {
    case entries, outbox

    var read: StaticString {
        switch self {
        case .entries: "SELECT entries FROM shared_library WHERE owner = ?"
        case .outbox: "SELECT outbox FROM shared_library WHERE owner = ?"
        }
    }

    var write: StaticString {
        switch self {
        case .entries: """
            INSERT INTO shared_library(owner, entries) VALUES (?, ?)
            ON CONFLICT(owner) DO UPDATE SET entries = excluded.entries
            """
        case .outbox: """
            INSERT INTO shared_library(owner, outbox) VALUES (?, ?)
            ON CONFLICT(owner) DO UPDATE SET outbox = excluded.outbox
            """
        }
    }
}
