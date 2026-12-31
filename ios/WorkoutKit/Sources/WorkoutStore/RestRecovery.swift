import WorkoutDomain

/// A change to the clocks themselves. `rest` dismisses or adjusts the rest.
public enum ClockChange: Sendable { case pause, resume, rest }

extension RestAlerts {
    /// The writer receives the observed expiry and applies it in the same
    /// transaction as the user action. The next deadline is never published
    /// until the writer commits. A failed retry keeps the old rest identity.
    public func startChange(previous: WorkoutSession?, change: ClockChange?, at instant: Int64,
                            write: @escaping @MainActor (WorkoutRest?) async throws -> TrainingSnapshot)
        -> Task<TrainingSnapshot, Error>
    {
        // Freeze before yielding the main actor. A deadline tick can run
        // between the tap and the first instruction of the writer task.
        if change == .pause { beginPause(at: instant) }
        if change == .rest { beginAdjustment() }
        return Task {
            if change == .resume { await beginResume() }
            do {
                let snapshot = try await write(observed)
                update(snapshot.session?.rest, pausedAt: snapshot.session?.pausedAt)
                return snapshot
            } catch StoreError.wrongSpace {
                leaveSpace()
                throw StoreError.wrongSpace
            } catch {
                if change != nil { update(previous?.rest, pausedAt: previous?.pausedAt) }
                throw error
            }
        }
    }
}
