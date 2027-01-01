#if DEBUG
import Foundation
import WorkoutDomain

/// The shared exercise library on the synthetic server: the rules of
/// library_list and library_submit in supabase/schema.sql. Debug builds only.
extension SyntheticAccountServer {
    struct SharedExercise: Codable, Sendable, Equatable {
        /// One saved suggestion as JSON.
        var data: String
        var id: String, key: String, owner: String
        var approved: Bool
    }

    /// A few exercises other people suggested and an admin approved. None is built in.
    public func seedLibrary() {
        let howTo: RecordValue = [
            "setup": .array(["Wedge one end of the bar in a corner."]),
            "steps": .array(["Turn the bar to one hip.", "Bring it back over your head."]),
            "cues": .array(["Keep your arms long."]), "mistakes": .array([]),
        ]
        let rows: [RecordValue] = [
            ["name": "Synthetic corner twist", "metric": "weight_reps", "muscles": .array(["obliques", "abs"]),
             "mains": 1, "equipment": .array(["barbell"]), "howto": howTo],
            ["name": "Synthetic sled row", "metric": "weight_reps", "muscles": .array(["upper back", "lats", "biceps"]),
             "mains": 2, "equipment": .array(["other"])],
        ]
        mutate { current in
            guard current.library == nil else { return }
            current.library = rows.compactMap { LibrarySuggestion($0) }.enumerated().map { index, item in
                SharedExercise(data: Self.text(item), id: "shared-seed-\(index)", key: item.key, owner: "", approved: true)
            }
        }
    }

    /// What an admin does on the web: everyone sees it from now on.
    public func approveSuggestion(_ name: String) {
        mutate { current in
            guard let index = current.library?.firstIndex(where: { $0.key == ExerciseLibrary.key(name) }) else { return }
            current.library?[index].approved = true
        }
    }

    public func rejectSuggestion(_ name: String) {
        mutate { $0.library?.removeAll { $0.key == ExerciseLibrary.key(name) && !$0.approved } }
    }

    /// Names suggested by an account, oldest first.
    public func suggestions(from email: String) -> [String] {
        let account = Self.account(email: email)
        return mutate { current in
            (current.library ?? []).filter { $0.owner == account }.compactMap { Self.fields($0)["name"]?.text }
        }
    }

    func library(_ operation: LibraryOperation, _ body: RecordValue, _ account: String,
                 _ current: inout State) -> RecordValue {
        var shared = current.library ?? []
        switch operation {
        case .list:
            return .array(shared.filter { $0.approved || $0.owner == account }.map { Self.row($0, account) })
        case .submit:
            guard let item = LibrarySuggestion(body) else { return LibraryRefusal.drop.reply }
            if let known = shared.first(where: { $0.key == item.key && ($0.approved || $0.owner == account) }) {
                return .array([Self.row(known, account)])
            }
            guard shared.filter({ $0.owner == account }).count < 20 else { return LibraryRefusal.drop.reply }
            let made = SharedExercise(data: Self.text(item), id: "shared-\(shared.count)", key: item.key,
                                      owner: account, approved: false)
            shared.append(made)
            current.library = shared
            return .array([Self.row(made, account)])
        }
    }

    private static func text(_ item: LibrarySuggestion) -> String {
        String(decoding: (try? item.recordValue.jsonData()) ?? Data(), as: UTF8.self)
    }

    private static func fields(_ entry: SharedExercise) -> RecordValue.Fields {
        (try? RecordValue(json: Data(entry.data.utf8)))?.fields ?? [:]
    }

    private static func row(_ entry: SharedExercise, _ account: String) -> RecordValue {
        var fields = fields(entry)
        fields["id"] = .string(entry.id)
        fields["status"] = entry.approved ? "approved" : "pending"
        fields["mine"] = .bool(entry.owner == account)
        return .object(fields)
    }
}
#endif
