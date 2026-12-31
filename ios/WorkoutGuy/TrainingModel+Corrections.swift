import SwiftUI
import WorkoutDomain
import WorkoutStore

/// The latest correction's Undo offer and any problem to show. Never persisted:
/// a relaunch keeps the correction and drops the offer.
struct CorrectionState {
    var receipt: CorrectionReceipt?
    var notice: String?
    /// Shown by the sheet that asked for an inline result, such as a set correction from exercise history.
    var failure: String?
    var retry: (() -> Void)?
    var problem: String?
}

private struct CorrectionResult: Sendable {
    let snapshot: TrainingSnapshot
    let receipt: CorrectionReceipt?
}

@MainActor private final class ReceiptHolder {
    var receipt: CorrectionReceipt?
}

extension CorrectionAction {
    var isUndo: Bool {
        if case .undo = self { return true }
        return false
    }
}

extension CorrectionReceipt {
    var text: String {
        let name = subject.isEmpty ? "Exercise" : subject
        return switch kind {
        case .setCorrected: "\(name) set corrected."
        case .setCleared: "\(name) set cleared."
        case .setAdded: "Set added to \(name)."
        case .setsChanged: "\(name) sets changed."
        case .perSide: "\(name) sides changed."
        case .edited: "\(name) changed."
        case .replaced: "\(name) replaced."
        case .swappedToday: "\(name) swapped for today."
        case .finishedEarly: "\(subject.isEmpty ? "Workout" : subject) finished early."
        case .workoutDiscarded: "Workout discarded."
        case .workoutDeleted: "\(subject.isEmpty ? "Workout" : subject) deleted."
        }
    }
}

extension CorrectionError {
    var message: String {
        switch self {
        case .changed: "This workout changed since you opened it. Review the latest results and try again."
        case .workoutRunning: "Nothing changed. Finish or discard the running workout first."
        case .programEnded: "Nothing changed. Reopen this program to correct its history."
        case .unavailable: "Nothing changed. That change isn’t available for this exercise or week."
        }
    }
}

extension CorrectionError {
    /// Undo writes everything or nothing, so a refused one leaves the newer data.
    var undoMessage: String {
        self == .changed
            ? "Couldn’t undo. Something else changed in this program since, maybe on another device. Everything stays as it is now."
            : message
    }
}

extension TrainingModel {
    /// The snapshot and the Undo receipt come from one transaction. Inline
    /// results stay in the asking sheet, which a root alert cannot cover.
    func correct(_ action: CorrectionAction, inline: Bool = false, done: (@MainActor () -> Void)? = nil) {
        guard let store, let space, !saving else { return }
        saving = true
        retry = nil
        corrections.failure = nil
        corrections.retry = nil
        #if DEBUG
        let fault = debug.correctionFault(action)
        let stale = debug.undoIsStale(action)
        #endif
        let stamp = TrainingWrite(at: Self.now, ids: RandomIDs())
        let lineup = snapshot?.lineup
        let editing = snapshot?.draft?.program.id
        let undoing = action.isUndo
        let holder = ReceiptHolder()
        let pending = alerts.startChange(previous: snapshot?.session, change: nil, at: stamp.at) { expired in
            let result = try await store.command(in: space) { tx in
                // A sync since the last refresh moves the revision. Undo checks
                // every row of the program itself.
                if !undoing, let lineup { try tx.checkLineup(lineup) }
                if let expired { try tx.expireRest(expired) }
                if let editing, let lineup { try tx.checkDraft(editing, reviewing: lineup) }
                let receipt = try tx.correct(action, stamp)
                #if DEBUG
                if stale { throw CorrectionError.changed }
                try fault.check()
                #endif
                return CorrectionResult(snapshot: try tx.trainingSnapshot(draft: editing), receipt: receipt)
            }
            holder.receipt = result.receipt
            return result.snapshot
        }
        let again: () -> Void = { [weak self] in self?.correct(action, inline: inline, done: done) }
        Task {
            do {
                let updated = try await pending.value
                #if DEBUG
                await debug.afterReply(.correction)
                #endif
                committed(to: store)
                guard self.store === store else { return }
                if let log = loggedPerformance { finishRecordNotice(for: log) }
                applyCorrectionSnapshot(updated)
                editor = nil
                correction = nil
                historyEditor = nil
                historyRevision += 1
                corrections.receipt = holder.receipt
                let text = holder.receipt?.text ?? (action.isUndo ? "Change undone." : nil)
                corrections.notice = text
                if let text { UIAccessibility.post(notification: .announcement, argument: text) }
                saving = false
                done?()
                persistExpiry()
            } catch _ where self.store !== store {
                // The space changed while this was saving. The screen is already another scope's.
            } catch StoreError.wrongSpace {
                invalidateShownSpace()
            } catch let request as DurationCorrection {
                saving = false
                correction = request
            } catch let refusal as ProgramPermissionError {
                saving = false
                editor = nil
                correction = nil
                historyEditor = nil
                corrections.problem = Self.refusal(refusal)
            } catch let error where error is ProgramScheduleError || error is WorkoutInputError {
                editor = nil
                correction = nil
                historyEditor = nil
                snapshot = nil
                await open()
                saving = false
                lineupChanged = snapshot != nil && error is ProgramScheduleError
                unsupportedMetric = snapshot != nil && error is WorkoutInputError
            } catch let problem as PhoneBackupError {
                saving = false
                let message = Self.backupEditMessage(problem)
                if inline {
                    corrections.failure = message
                } else {
                    editor = nil
                    correction = nil
                    historyEditor = nil
                    corrections.problem = message
                }
            } catch let problem as CorrectionError {
                await reviewChanged(undoing ? problem.undoMessage : problem.message)
            } catch is HistoryError {
                await reviewChanged(CorrectionError.changed.message)
            } catch StoreError.invalidRecord {
                // A stale workout revision or an incompatible row. Nothing was written.
                let problem = CorrectionError.changed
                await reviewChanged(undoing ? problem.undoMessage : problem.message)
            } catch {
                saving = false
                if inline {
                    corrections.failure = "Couldn’t save. Nothing changed. Check your entries and free space, then try again."
                    corrections.retry = again
                } else {
                    retry = again
                    showFailure = true
                }
            }
        }
    }

    /// Reviewed rows changed or the program is incompatible. Reload and say so.
    private func reviewChanged(_ message: String) async {
        corrections = CorrectionState()
        editor = nil
        correction = nil
        historyEditor = nil
        snapshot = nil
        await open()
        saving = false
        // Reloading removes the Progress sheet too. Show the error on
        // the restored screen so it doesn't vanish with the old editor.
        if snapshot != nil { corrections.problem = message }
    }

    /// Open the reviewed form of a completed set for correction. Nil when the
    /// set is no longer the live log of a phone-loggable exercise.
    func completedSet(for log: RecordValue) async throws -> CompletedSet? {
        guard let store, let space else { throw StoreError.wrongSpace }
        return try await store.command(in: space) { try $0.completedSet(for: log) }
    }

    func earlierNote(exercise: RecordKey, week: Int) async -> EarlierNote? {
        guard let store, let space else { return nil }
        return try? await store.command(in: space) { try $0.earlierNote(exercise: exercise, week: week) }
    }
}
