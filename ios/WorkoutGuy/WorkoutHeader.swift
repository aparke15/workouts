import SwiftUI

/// The app's name and tools on the first page, the page's name on the others. Signed in, it also shows
/// the sync status, and on the first page the space.
struct WorkoutHeader: View {
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    @Environment(\.dynamicTypeSize) private var size
    @Binding var tab: WorkoutTab
    @Binding var showBackups: Bool
    /// The pages are below, not a workout, a timer or a draft.
    let browsing: Bool
    let checkingLaunch: Bool
    /// The page this header is for. On iOS 18, a page that opens in the same moment as its height
    /// changes takes touches only down to the old height, so the header changes just after the page.
    @State private var page = WorkoutTab.workout

    var body: some View {
        let home = browsing && page == .workout
        let signedIn = account.snapshot.phase == .ready
        // Large text gives the status a line of its own. It's there whenever someone is signed in, so
        // the page doesn't move when a sync starts or ends.
        let ownLine = size.isAccessibilitySize
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if browsing && page != .workout {
                    Text(page.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("heading.\(page.rawValue)")
                } else {
                    Image(systemName: "dumbbell.fill").foregroundStyle(.themeHit).accessibilityHidden(true)
                    Text("workout guy")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("home.title")
                        .accessibilityValue(checkingLaunch ? "Network guard active" : "")
                }
                Spacer()
                if model.saving { ProgressView() }
                if signedIn, !home, !ownLine { status }
                if home, let lineup = model.snapshot?.lineup {
                    WorkoutTools(lineup: lineup, showBackups: $showBackups)
                }
            }
            if signedIn, ownLine { status }
            if signedIn, home {
                HStack {
                    AccountSpaceChip()
                    Spacer()
                    if !ownLine { status.layoutPriority(1) }
                }
            }
        }
        .padding()
        .onAppear { page = tab }
        .onChange(of: tab) { DispatchQueue.main.async { page = tab } }
    }

    @ViewBuilder private var status: some View {
        if model.store?.isLocal == false {
            Button { tab = .account } label: {
                // Inside the label, or only the text takes taps.
                SyncStatusRow(counts: false).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Account")
            .accessibilityIdentifier("account.openSync")
        }
    }
}
