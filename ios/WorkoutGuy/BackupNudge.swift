import SwiftUI
import WorkoutDomain
import WorkoutStore

extension TrainingModel {
    /// Only once the file is saved. Opening or cancelling the export doesn't count.
    func backupSaved() async {
        let at = Self.now
        try? await writer?.noteBackup(at: at)
        updateBackupFacts { $0.exportedAt = at }
    }

    /// Hides the reminder now. If the write fails, it returns with the next launch.
    func snoozeBackupReminder() {
        let until = Self.now + BackupFacts.snooze
        updateBackupFacts { $0.snoozedUntil = until }
        Task { try? await writer?.snoozeBackupReminder(until: until) }
    }
}

/// Web's BackupNudge.tsx, on the Workout tab: nothing has left this phone for
/// 30 days. Tabs are hidden during a workout, and so is this.
struct BackupNudge: View {
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    @Environment(\.dynamicTypeSize) private var size
    @Binding var showBackups: Bool

    /// Older training can arrive or move into the account just before the
    /// first sync finishes. Don't flash the card in between.
    private func firstSync(_ facts: BackupFacts) -> Bool {
        guard facts.signedIn, facts.syncedAt == nil else { return false }
        return account.snapshot.activity == .syncing || account.snapshot.activity == .loading
    }

    var body: some View {
        if let facts = model.snapshot?.backup, facts.remind(at: model.recoveryClock), !firstSync(facts) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            WorkoutCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Back up your training").font(.headline).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("backup.nudge")
                    Text(facts.signedIn
                         ? "This iPhone hasn’t synced or saved a backup in the last 30 days. Your latest training may be only on this iPhone."
                         : "You haven’t saved a backup in the last 30 days. Without an account, your training is only on this iPhone, in your own iPhone backups and in files you’ve saved.")
                        .font(.subheadline).foregroundStyle(.themeDim)
                        .fixedSize(horizontal: false, vertical: true)
                    layout {
                        Button("Back up now") { showBackups = true }
                            .buttonStyle(WorkoutButtonStyle(variant: .primary))
                            .accessibilityIdentifier("backup.nudge.open")
                        Button("Later") { model.snoozeBackupReminder() }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                            .accessibilityHint("Hides this reminder for a week")
                            .accessibilityIdentifier("backup.nudge.later")
                    }
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }
}
