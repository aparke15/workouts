import Foundation
import WorkoutDomain
import WorkoutStore

extension TrainingModel {
    func timers(_ action: TimerAction? = nil, reviewing review: TimerLibrary? = nil,
                at time: Int64? = nil, close: Bool = false) {
        guard !saving, let store, let space, snapshot?.session == nil else { return }
        saving = true
        retry = nil
        let stamp = TrainingWrite(at: time ?? Self.now, ids: RandomIDs())
        #if DEBUG
        let fault = debug.timerFault(action, reviewing: review)
        #endif
        Task {
            // The next scope owns the flag once this one has been left.
            var left = false
            defer { if !left { saving = false } }
            do {
                #if DEBUG
                try await fault.beforeChange(store, in: space, reviewing: review, stamp)
                #endif
                let result = try await store.command(in: space) { tx -> (
                    library: TimerLibrary?, snapshot: TrainingSnapshot?, recovered: Bool
                ) in
                    guard try tx.activeSession() == nil else { throw TimerError.stale }
                    if close {
                        guard try tx.resumedTimers() == nil else { throw TimerError.stale }
                        return (nil, try tx.trainingSnapshot(), false)
                    }
                    guard let action, let review else { return (try tx.timerLibrary(), nil, false) }
                    if let recovered = try tx.recoverTimerEditor(action, reviewing: review) {
                        return (recovered, nil, true)
                    }
                    let library = try tx.changeTimer(action, reviewing: review, stamp)
                    #if DEBUG
                    try fault.write.check()
                    #endif
                    return (library, nil, false)
                }
                #if DEBUG
                if case .countdown = action { await debug.afterReply(.timer) }
                #endif
                guard self.store === store else { left = true; return }
                if let action, !result.recovered {
                    switch action {
                    case .save, .delete, .undoDelete, .countdown: committed(to: store)
                    case .start, .run: break // A running timer stays on this phone.
                    }
                }
                if let fresh = result.snapshot { snapshot = fresh }
                if result.library?.editor != nil { timerScreenID = UUID() }
                timerLibrary = result.library
                timerEditor = result.library?.editor
                timerNotice = nil
                if result.recovered {
                    timersChanged = true
                } else if case .start = action {
                    freshInterval = true
                } else if case .save = action {
                    timerNotice = "Timer saved"
                } else if case .undoDelete = action {
                    timerNotice = "Timer restored"
                }
            } catch _ where self.store !== store {
                // The space changed while this was saving. The screen is already another scope's.
                left = true
            } catch StoreError.sqlite, is CocoaError {
                retry = { [weak self] in
                    self?.timers(action, reviewing: review, at: stamp.at, close: close)
                }
                showFailure = true
            } catch {
                // Space, authority and lifecycle failures must also drop
                // the draft and any retry closure before reopening.
                await reloadTimers()
            }
        }
    }

    private func reloadTimers() async {
        timerEditor = nil
        timerLibrary = nil
        timerNotice = nil
        timerScreenID = UUID()
        snapshot = nil
        await open()
        timersChanged = snapshot != nil
    }
}
