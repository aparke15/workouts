import Foundation
import WorkoutDomain

public enum TimerError: Error { case stale, invalid }

/// The exact source row travels with an edit, even when tried as a run
/// before saving. A stale editor cannot claim another timer with the same ID.
public struct TimerDraft: Sendable {
    public var name: String
    public var timer: RecordValue
    fileprivate let original: RecordValue?
    fileprivate let origin: TimerOrigin?
    public var id: RecordKey? { original?.id }
    public let isCopy: Bool

    public init(_ preset: TimerPreset) {
        name = ""
        timer = preset.timer
        original = nil
        origin = nil
        isCopy = false
    }

    fileprivate init(name: String, timer: RecordValue, original: RecordValue?, origin: TimerOrigin, isCopy: Bool = false) {
        self.name = name
        self.timer = timer
        self.original = original
        self.origin = origin
        self.isCopy = isCopy
    }
}

fileprivate struct TimerOrigin: Sendable, Equatable {
    let space: ShownSpace
    let connection: UUID
}

public struct StandaloneRun: Sendable {
    public let draft: TimerDraft
    public let timeline: IntervalTimer
    public let clock: IntervalRun
    public var title: String {
        let title = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? IntervalTimer(draft.timer)?.describe(draft.timer) ?? "Timer" : title
    }
}

private struct RunCheckpoint: Codable {
    let name: String
    let timer: Data
    let original: Data?
    let countdown: Int
    let editing: Bool
    let isCopy: Bool? // Absent in earlier checkpoints.
    var clock: IntervalRun

    func display(in origin: TimerOrigin) throws -> StandaloneRun {
        let draft = try TimerDraft(name: name, timer: RecordValue(json: timer),
                                   original: original.map { try RecordValue(json: $0) }, origin: origin,
                                   isCopy: isCopy == true)
        guard let timeline = IntervalTimer(draft.timer, countdown: countdown) else { throw TimerError.invalid }
        return StandaloneRun(draft: draft, timeline: timeline, clock: clock)
    }
}

public struct TimerLibrary: Sendable {
    public let saved: [TimerDraft]
    public let countdown: Int
    public let running: StandaloneRun?
    public let editor: TimerDraft?
    public let deleted: TimerDraft?
    fileprivate let origin: TimerOrigin
    fileprivate let revision: Int64

    // An external change to the source removes update and delete authority.
    // Bind even a new preset to the destination of its recovered review.
    fileprivate func reviewedDraft(_ draft: TimerDraft) -> TimerDraft {
        let changed = draft.original.map { old in !saved.contains { $0.original == old } } ?? false
        return TimerDraft(name: draft.name, timer: draft.timer, original: changed ? nil : draft.original,
                          origin: origin, isCopy: changed || draft.isCopy)
    }
}

public enum TimerAction: Sendable {
    case save(TimerDraft)
    case delete(RecordKey)
    case undoDelete
    case countdown(Int)
    case start(TimerDraft, fromEditor: Bool)
    case run(IntervalCommand)
}

extension StoreCommand {
    private var timerOrigin: TimerOrigin { TimerOrigin(space: space, connection: db.connectionID) }
    private var timerOwner: [Value] { [.text(space.owner.namespace)] }

    private func checkpoint() throws -> RunCheckpoint? {
        try db.first("SELECT data FROM standalone_runs WHERE owner = ?", timerOwner) {
            try JSONDecoder().decode(RunCheckpoint.self, from: $0.blob(0))
        }
    }

    var hasStandaloneRun: Bool {
        get throws {
            try db.integer("SELECT count(*) FROM standalone_runs WHERE owner = ?", timerOwner) != 0
        }
    }

    public func resumedTimers() throws -> TimerLibrary? {
        try hasStandaloneRun ? timerLibrary() : nil
    }

    public func timerLibrary() throws -> TimerLibrary {
        try timers()
    }

    private func timers(saved: [TimerDraft]? = nil, editor: TimerDraft? = nil,
                        deleted: TimerDraft? = nil) throws -> TimerLibrary {
        let rows = try saved ?? db.rows("""
            SELECT payload FROM records WHERE owner = ? AND record_set = 'account'
                AND space IS NULL AND kind = 'timers' AND deleted_at IS NULL
            """, timerOwner) { row -> RecordValue in
                try Task.checkCancellation()
                return try RecordValue(json: row.blob(0))
            }.sorted {
                ($0["updatedAt"].number ?? 0, $0.id) > ($1["updatedAt"].number ?? 0, $1.id)
            }.map { TimerDraft(name: $0["name"].text ?? "", timer: $0["timer"], original: $0, origin: timerOrigin) }
        return try TimerLibrary(saved: rows, countdown: countdownSeconds(), running: checkpoint()?.display(in: timerOrigin),
                                editor: editor, deleted: deleted, origin: timerOrigin,
                                revision: snapshotRevision)
    }

    // Rebind only submitted editor values after a revision conflict.
    // No retry is dispatched and no records are written during recovery.
    public func recoverTimerEditor(_ action: TimerAction, reviewing review: TimerLibrary) throws -> TimerLibrary? {
        guard review.origin == timerOrigin, review.running == nil, review.revision != snapshotRevision,
              try activeSession() == nil, try !hasStandaloneRun else { return nil }
        let draft: TimerDraft
        switch action {
        case .save(let value), .start(let value, fromEditor: true): draft = value
        default: return nil
        }
        try validateTimer(draft, reviewing: review, saving: false)
        let latest = try timerLibrary()
        let editor = latest.reviewedDraft(draft)
        return try timers(saved: latest.saved, editor: editor)
    }

    @discardableResult
    public func changeTimer(_ action: TimerAction, reviewing review: TimerLibrary,
                            _ stamp: TrainingWrite) throws -> TimerLibrary {
        guard review.origin == timerOrigin else { throw StoreError.wrongSpace }
        guard review.revision == snapshotRevision, review.revision == version - 1 else { throw TimerError.stale }
        try Task.checkCancellation()
        if case .run(let command) = action {
            guard var saved = try checkpoint(), let running = review.running else { throw TimerError.stale }
            switch command {
            case .control(let action):
                guard saved.clock.apply(action, timer: running.timeline, at: stamp.at) else { throw TimerError.stale }
            case .observeFinish:
                guard saved.clock.observeFinish(running.timeline, at: stamp.at) else { throw TimerError.stale }
            case .useResult, .cancel:
                if case .useResult = command, !saved.clock.stopped { throw TimerError.stale }
                try db.execute("DELETE FROM standalone_runs WHERE owner = ?", timerOwner)
                let editor = saved.editing ? review.reviewedDraft(running.draft) : nil
                return try timers(saved: review.saved, editor: editor)
            case .start: throw TimerError.invalid
            }
            try db.execute("UPDATE standalone_runs SET data = ? WHERE owner = ?",
                           [.blob(try JSONEncoder().encode(saved))] + timerOwner)
            return try timers(saved: review.saved)
        }
        guard review.running == nil else { throw TimerError.stale }
        switch action {
        case .run: throw TimerError.invalid
        case .countdown(let seconds):
            guard [0, 3, 5, 10].contains(seconds) else { throw TimerError.invalid }
            let old = try settingsRow()
            var fields: RecordValue.Fields = old?["deletedAt"] == .null ? old?.fields ?? [:] : [:]
            fields["id"] = "settings"
            fields["createdAt"] = old?.fields?["createdAt"] ?? stamp.time
            fields["updatedAt"] = stamp.time
            fields["countdown"] = .integer(Int64(seconds))
            try write(.accountSettings, .object(fields))
            return try timers(saved: review.saved)
        case .delete(let key):
            guard let draft = review.saved.first(where: { $0.id == key }), let old = draft.original
            else { throw TimerError.stale }
            try revise(.timers, old, stamp) { $0["deletedAt"] = stamp.time }
            return try timers(deleted: draft)
        case .undoDelete:
            guard let old = review.deleted?.original else { throw TimerError.stale }
            try revise(.timers, old, stamp) { _ in }
            return try timers()
        case .start(let draft, let editing):
            try validateTimer(draft, reviewing: review, saving: false)
            guard try activeSession() == nil else { throw TimerError.stale }
            let saved = try RunCheckpoint(name: draft.name,
                                          timer: draft.timer.jsonData(), original: draft.original?.jsonData(),
                                          countdown: review.countdown, editing: editing,
                                          isCopy: draft.isCopy, clock: IntervalRun(at: stamp.at))
            try db.execute("INSERT INTO standalone_runs(owner, data) VALUES (?, ?)",
                           timerOwner + [.blob(try JSONEncoder().encode(saved))])
            return try timers(saved: review.saved)
        case .save(let draft):
            try validateTimer(draft, reviewing: review, saving: true)
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard var fields = draft.original?.fields ?? stamp.newRow([:]).fields else { throw TimerError.invalid }
            if fields["createdAt"] == nil { fields["createdAt"] = stamp.time }
            fields["name"] = .string(name)
            fields["timer"] = draft.timer
            fields["updatedAt"] = stamp.time
            let row = RecordValue.object(fields)
            if draft.original == nil { try insert(.timers, row) }
            else { try write(.timers, row) }
            return try timers(editor: TimerDraft(name: name, timer: draft.timer, original: row, origin: timerOrigin))
        }
    }

    private func validateTimer(_ draft: TimerDraft, reviewing review: TimerLibrary, saving: Bool) throws {
        if let origin = draft.origin, origin != timerOrigin { throw TimerError.stale }
        if let old = draft.original, !review.saved.contains(where: { $0.original == old }) { throw TimerError.stale }
        guard draft.name.utf16.count <= Limits.name, IntervalTimer(draft.timer) != nil,
              !saving || !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw TimerError.invalid }
    }
}
