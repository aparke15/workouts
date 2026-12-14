import WorkoutDomain

public enum PauseChange: Sendable { case pause, resume }

extension RestAlerts {
    /// The writer receives the observed expiry and applies it in the same
    /// transaction as the user action. The next deadline is never published
    /// until the writer commits. A failed retry keeps the old rest identity.
    public func commitChange(previous: WorkoutSession?, change: PauseChange?, at instant: Int64,
                             write: (WorkoutRest?) async throws -> TrainingSnapshot) async throws -> TrainingSnapshot {
        switch change {
        case .pause: beginPause(at: instant)
        case .resume: await beginResume()
        case nil: break
        }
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
