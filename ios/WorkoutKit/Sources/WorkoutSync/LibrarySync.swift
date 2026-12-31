import Foundation
import WorkoutDomain
import WorkoutStore

// The shared exercise library over the account's session (web runner.ts
// `refreshLibrary`, supabase.ts `libraryList` and `librarySubmit`).

enum LibraryOperation: String, CaseIterable, Sendable {
    case list = "library.list"
    case submit = "library.submit"
}

/// The server answered, but didn't take the suggestion.
enum LibraryRefusal: String, Sendable {
    /// It never will as it stands: bad input, or over a limit. Web drops it.
    case drop
    /// Something else went wrong with this one. It waits for the next sync.
    case keep

    var reply: RecordValue { ["refusal": .string(rawValue)] }

    /// Postgres error codes. Session and permission errors stay errors.
    static func from(code: String?) -> LibraryRefusal? {
        guard let code, code.utf8.count == 5, !["28000", "42501"].contains(code) else { return nil }
        return ["22023", "54000"].contains(code) ? .drop : .keep
    }
}

extension SupabaseSessionTransport {
    func library(_ operation: LibraryOperation, _ body: RecordValue, access: String) async throws -> Data {
        let rpc = try url("rest/v1/rpc/library_" + (operation == .list ? "list" : "submit"))
        switch operation {
        case .list:
            let reply = try await fetch(request("POST", rpc, body: [:], bearer: access), .rest).value
            guard reply.elements != nil else { throw SessionError.unavailable }
            return try reply.jsonData()
        case .submit:
            // Only what was checked on this phone goes out.
            guard let item = LibrarySuggestion(body)?.recordValue else { throw SessionError.unavailable }
            let arguments: RecordValue = [
                "p_name": item["name"], "p_metric": item["metric"], "p_muscles": item["muscles"],
                "p_equipment": item["equipment"], "p_mains": item["mains"], "p_howto": item["howto"],
            ]
            let reply = try await fetch(request("POST", rpc, body: arguments, bearer: access), .rest) {
                LibraryRefusal.from(code: $0["code"].text)?.reply
            }
            return try reply.value.jsonData()
        }
    }
}

extension AccountService {
    static let libraryInterval: Int64 = 3_600_000

    /// Send waiting suggestions, then refresh this phone's copy of the shared
    /// library, at most hourly unless something was sent. True when the saved
    /// copy changed. Never fails anything: what didn't work waits for the next
    /// sync. Asking again while it runs makes it go round once more.
    public func refreshLibrary(in scope: ScopeToken, online: Bool) async -> Bool {
        guard online, isCurrent(scope) else { return false }
        guard libraryRun != scope else {
            libraryAgain = true
            return false
        }
        libraryRun = scope
        var changed = false
        repeat {
            libraryAgain = false
            changed = (try? await updateLibrary(in: scope)) == true || changed
        } while libraryRun == scope && libraryAgain
        // A newer grant may have started its own run meanwhile.
        if libraryRun == scope { libraryRun = nil }
        return changed
    }

    private func updateLibrary(in scope: ScopeToken) async throws -> Bool {
        let (waiting, fetched) = try await perform(in: scope) {
            (try $0.waitingSuggestions(), try $0.sharedLibraryFetchedAt())
        }
        try await send(waiting, in: scope)
        if waiting.isEmpty, let fetched, (0..<Self.libraryInterval).contains(time() - fetched) { return false }
        let reply = try RecordValue(json: await scoped(ScopedRequest(operation: LibraryOperation.list.rawValue), in: scope))
        guard let rows = reply.elements else { throw AccountError.unavailable }
        let entries = rows.compactMap(SharedLibrary.parse), at = time()
        return try await perform(in: scope) {
            let before = try $0.sharedEntries()
            try $0.storeSharedLibrary(entries, at: at)
            return try $0.sharedEntries() != before
        }
    }

    /// Stops at the first one that gets no answer. Each could take as long to fail again.
    private func send(_ waiting: [LibrarySuggestion], in scope: ScopeToken) async throws {
        for item in waiting {
            let request = ScopedRequest(operation: LibraryOperation.submit.rawValue, body: try item.recordValue.jsonData())
            let reply: RecordValue
            do { reply = try RecordValue(json: await scoped(request, in: scope)) }
            catch AccountError.denied { continue }
            if reply["refusal"].text == LibraryRefusal.keep.rawValue { continue }
            try await perform(in: scope) { try $0.removeSuggestion(item) }
        }
    }

    /// Web sends the queue in the sync before it signs out. Whatever can't go is lost.
    func sendWaitingSuggestions() async {
        guard let scope = openScope, let waiting = try? await perform(in: scope, { try $0.waitingSuggestions() })
        else { return }
        try? await send(waiting, in: scope)
    }
}
