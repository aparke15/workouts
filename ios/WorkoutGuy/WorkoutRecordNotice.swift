import SwiftUI
import WorkoutDomain
import WorkoutStore

/// Feedback is transient and read-only, after the save. It never moves
/// the logging controls or turns a history read failure into a failed set.
struct WorkoutRecordNotice: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.calendar) private var calendar
    @State private var message: String?

    var body: some View {
        ZStack {
            if let message {
                Label(message, systemImage: "trophy.fill")
                    .font(.headline)
                    .foregroundStyle(theme.onHit)
                    .padding(12)
                    .background(theme.hit, in: .rect(cornerRadius: 16))
                    .accessibilityIdentifier("workout.record")
                    .padding()
            }
        }
        .allowsHitTesting(false)
        .task(id: model.loggedPerformance?.id) {
            message = nil
            guard let log = model.loggedPerformance, let store = model.store, let space = model.space else { return }
            // Rebuilding the logger after Go to must not announce this result again.
            // A newer set may already have replaced it when this task is cancelled.
            defer { model.finishRecordNotice(for: log) }
            let dates = LocalDates(calendar: calendar)
            do {
                let records = try await store.command(in: space) { try $0.achievements(for: log, dates: dates) }
                guard !Task.isCancelled, model.space == space, model.loggedPerformance == log, !records.isEmpty else { return }
                let text = "New PR · " + records.map(\.recordLabel).joined(separator: " · ")
                message = text
                UIAccessibility.post(notification: .announcement, argument: text)
                try await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { message = nil }
            } catch { /* The workout remains usable when the optional history read fails. */ }
        }
    }
}
