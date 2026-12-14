import SwiftUI
import UserNotifications
import WorkoutDomain
import WorkoutStore

/// One generic, one-shot system request for the shown workout. In the
/// foreground the countdown itself displays completion, with no second alarm.
@MainActor @Observable
final class RestAlerts {
    enum State { case available, enabled, denied, failed }
    private(set) var state: State = .available
    private let identifier = "workout.rest"
    private let center = UNUserNotificationCenter.current()
    private var current: WorkoutRest?
    private var revision = 0

    func enable() async {
        #if DEBUG
        if TrainingModel.testing {
            state = .denied
            return
        }
        #endif
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
            refresh()
        } catch {
            state = .failed
        }
    }

    func update(_ session: WorkoutSession?) {
        let next = session?.pausedAt == nil ? session?.rest : nil
        let replaced = current != nil && current != next
        current = next
        #if DEBUG
        if TrainingModel.testing { return }
        #endif
        if replaced || next == nil { cancel() }
        refresh()
    }

    private func cancel() {
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func refresh() {
        #if DEBUG
        if TrainingModel.testing { return }
        #endif
        revision += 1
        guard let rest = current else { return }
        let expected = revision
        Task {
            let settings = await center.notificationSettings()
            let pending = await center.pendingNotificationRequests()
            // A pause, undo or newer log can commit while checking permission.
            guard revision == expected else { return }
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: state = .enabled
            case .notDetermined: state = .available
            default: state = .denied
            }
            let existing = pending.first { $0.identifier == identifier }
            let action = RestAlertAction.reconcile(rest: rest, at: TrainingModel.now,
                                                   authorized: state == .enabled,
                                                   pending: existing?.content.userInfo["rest"] as? String)
            switch action {
            case .keep: break
            case .cancel: cancel()
            case .schedule(let key, let remaining): schedule(key, after: remaining, revision: expected)
            }
        }
    }

    private func schedule(_ key: String, after remaining: Int64, revision expected: Int) {
        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = "Ready for your next set?"
        content.sound = .default
        content.userInfo = ["rest": key]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Double(remaining) / 1000, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        // Submit synchronously on the main actor, so a later cancellation
        // is always sent after this add, even if its completion is late.
        center.add(request) { error in
            guard error != nil else { return }
            Task { @MainActor in
                if self.revision == expected { self.state = .failed }
            }
        }
    }
}
