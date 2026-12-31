import UserNotifications
import WorkoutDomain

/// One generic request. Without a delegate, iOS keeps it quiet while the app is
/// in front, where RestCue plays instead.
@MainActor
final class SystemRestNotifications: RestNotificationCenter {
    private let identifier = "workout.rest"
    private let center = UNUserNotificationCenter.current()

    func requestPermission() async throws {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
    }

    func permission() async -> RestAlerts.State {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: .enabled
        case .notDetermined: .available
        default: .denied
        }
    }

    private func key(_ request: UNNotificationRequest) -> String? {
        guard request.identifier == identifier else { return nil }
        return request.content.userInfo["rest"] as? String
    }

    func pendingKey() async -> String? {
        let requests = await center.pendingNotificationRequests()
        return requests.compactMap { key($0) }.first
    }

    func deliveredKeys() async -> Set<String> {
        let delivered = await center.deliveredNotifications()
        return Set(delivered.compactMap { key($0.request) })
    }

    func cancelPending() {
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    func clearDelivered() {
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func submit(key: String, afterMs: Int64, failed: @escaping @MainActor @Sendable () -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "Rest complete"
        content.body = "Ready for your next set?"
        content.sound = .default
        content.userInfo = ["rest": key]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: Double(afterMs) / 1000, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        center.add(request) { error in
            if error != nil { Task { @MainActor in failed() } }
        }
    }
}

#if DEBUG
/// UUID-scoped XCUITests replace only the OS boundary. They still use the
/// production coordinator, including permission refresh and delivery checks.
@MainActor
final class TestRestNotifications: RestNotificationCenter {
    var authorization = RestAlerts.State.available
    var delivered: Set<String> = []
    func requestPermission() async throws { authorization = .denied }
    func permission() async -> RestAlerts.State { authorization }
    func pendingKey() async -> String? { nil }
    func deliveredKeys() async -> Set<String> { delivered }
    func cancelPending() {}
    func clearDelivered() { delivered.removeAll() }
    func submit(key: String, afterMs: Int64, failed: @escaping @MainActor @Sendable () -> Void) {
        preconditionFailure("Notifications not authorized in UI tests")
    }
}
#endif
