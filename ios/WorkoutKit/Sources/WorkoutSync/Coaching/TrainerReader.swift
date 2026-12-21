import Foundation
import WorkoutDomain
import WorkoutStore

/// One card of the clients overview (GLOSSARY: Client overview).
public struct ClientCard: Sendable, Equatable, Identifiable {
    public enum CheckInState: Sendable, Equatable {
        /// The client does not share check-ins with you.
        case notShared
        /// Shared, nothing this week or last.
        case empty
        case reading(CheckInReading)
    }

    public let space: CoachingSpace
    /// Nil when their space could not be read.
    public let summary: ClientSummary?
    /// Nil when shares could not be read at all.
    public let checkIn: CheckInState?

    public var id: String { space.id }
}

/// src/sync/trainerView.ts: what a trainer reads of each client's space
/// without loading it. Results live in memory only: nothing read here is
/// written to SQLite, logged or exported.
struct TrainerReader: Sendable {
    let transport: any CoachingTransport
    let rules: ClientOverviewRules

    /// Each row checked once. Only kinds asked for, only valid records.
    static func valid(_ rows: [CoachingRow], kinds: Set<RecordKind>) -> [RecordKind: [RecordValue]] {
        var out: [RecordKind: [RecordValue]] = [:]
        for row in rows where kinds.contains(row.kind) && row.kind.isValid(row.data) {
            out[row.kind, default: []].append(row.data)
        }
        return out
    }

    /// Every sharing client's check-ins from the last two weeks, by space.
    /// Spaces missing from the map do not share.
    func checkInsBySpace(now: Int64) async throws -> [String: [RecordValue]] {
        let week = rules.dates.weekStartKey(now)
        let since = rules.dates.previousWeekKey(week) ?? week
        var out = [String: [RecordValue]]()
        for shared in try await transport.sharedCheckIns(since: since) {
            var list = out[shared.space] ?? []
            if let row = shared.row, RecordKind.checkIns.isValid(row) { list.append(row) }
            out[shared.space] = list
        }
        return out
    }

    func records(_ space: String, now: Int64) async throws -> ClientRecords {
        let since = now - Int64(ClientOverviewRules.weeks + 1) * CoachingCalendar.weekMs
        let planKinds: [RecordKind] = [.programs, .programStates, .days, .exercises]
        let trainingKinds: [RecordKind] = [.workouts, .setLogs, .exerciseNotes, .noteReplies]
        async let plan = transport.spaceRecords(space: space, kinds: planKinds, since: nil)
        async let recent = transport.spaceRecords(space: space, kinds: trainingKinds, since: since)
        let k = Self.valid(try await plan + recent, kinds: Set(planKinds + trainingKinds))
        return ClientRecords(programs: k[.programs] ?? [], states: k[.programStates] ?? [], days: k[.days] ?? [],
                             exercises: k[.exercises] ?? [], workouts: k[.workouts] ?? [], logs: k[.setLogs] ?? [],
                             notes: k[.exerciseNotes] ?? [], replies: k[.noteReplies] ?? [])
    }

    func card(_ space: CoachingSpace, now: Int64, shared: [String: [RecordValue]]?) async throws -> ClientCard {
        var summary: ClientSummary?
        do {
            summary = rules.summarize(try await records(space.id, now: now), now: now)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            summary = nil
        }
        let checkIn: ClientCard.CheckInState? = shared.map { map in
            guard let list = map[space.id] else { return .notShared }
            return CheckIns.latest(list, now: now, calendar: rules.dates).map(ClientCard.CheckInState.reading) ?? .empty
        }
        return ClientCard(space: space, summary: summary, checkIn: checkIn)
    }

    /// Every client at once (an account has at most 50), in the order given.
    /// `onCard` hears of each as soon as it is complete.
    func overview(_ spaces: [CoachingSpace], now: Int64,
                  onCard: @escaping @Sendable (ClientCard) async -> Void) async throws -> [ClientCard] {
        let shared: [String: [RecordValue]]?
        do {
            shared = try await checkInsBySpace(now: now)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            shared = nil
        }
        return try await withThrowingTaskGroup(of: (Int, ClientCard).self) { group in
            for (i, space) in spaces.enumerated() {
                group.addTask {
                    let card = try await card(space, now: now, shared: shared)
                    await onCard(card)
                    return (i, card)
                }
            }
            var cards = [ClientCard?](repeating: nil, count: spaces.count)
            for try await (i, card) in group { cards[i] = card }
            return cards.compactMap { $0 }
        }
    }

    /// Every program in a client's space with its state, as their workout tab reads it.
    func programs(_ space: String) async throws -> (programs: [RecordValue], states: [RecordValue]) {
        let k = Self.valid(try await transport.spaceRecords(space: space, kinds: [.programs, .programStates], since: nil),
                           kinds: [.programs, .programStates])
        return (k[.programs] ?? [], k[.programStates] ?? [])
    }

    /// The client's weigh-ins, if they share them; otherwise none.
    func bodyEntries(_ space: String) async throws -> [RecordValue] {
        Self.valid(try await transport.sharedBodyEntries(space: space), kinds: [.bodyEntries])[.bodyEntries] ?? []
    }
}
