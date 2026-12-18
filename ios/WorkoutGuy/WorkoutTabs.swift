import SwiftUI
import WorkoutDomain
import WorkoutStore

enum WorkoutTab: String, CaseIterable {
    case workout, progress, calendar, account

    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .workout: "dumbbell"
        case .progress: "chart.xyaxis.line"
        case .calendar: "calendar"
        case .account: "person.crop.circle"
        }
    }
}

struct WorkoutTools: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    @Binding var showBackups: Bool

    var body: some View {
        HStack(spacing: 4) {
            Button("Timers", systemImage: "timer") { model.timers() }
                .accessibilityIdentifier("workout.timers")
            Button("Programs", systemImage: "list.bullet.rectangle") { model.editor = .programs(lineup) }
                .accessibilityHint("Create, copy, schedule, delete or restore a program")
                .accessibilityIdentifier("workout.programs")
            Button("Backups", systemImage: "externaldrive") { showBackups = true }
                .accessibilityIdentifier("home.backups")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
    }
}

extension View {
    // Keep local drafts, disclosures and scroll positions alive. Inactive
    // pages must not intercept touches or appear in the accessibility tree.
    func tabVisible(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
    }
}

struct WorkoutTabs: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    @Binding var tab: WorkoutTab
    @Binding var showBackups: Bool
    let lineup: ProgramLineup
    let programs: [TrainingProgram]
    @State private var visitedHistory = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if let notice = model.recoveryNotice {
                    ProgramRecoveryNotice(notice: notice, lineup: lineup)
                }
                if lineup.schedule.entries.isEmpty {
                    NewProgramView(lineup: lineup)
                } else {
                    ProgramView(lineup: lineup, programs: programs)
                }
            }
            .scrollContentBackground(.hidden)
            .tabVisible(tab == .workout)
            if visitedHistory {
                HistoryView(tab: tab)
                    #if DEBUG
                    .transformEnvironment(\.timeZone) { [zone = model.testHistoryZone] value in
                        if let zone { value = zone }
                    }
                    #endif
                    .tabVisible(tab == .calendar || tab == .progress)
            }
            account.tabVisible(tab == .account)
        }
        .background(theme.base)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 0) {
                    ForEach(WorkoutTab.allCases, id: \.self) { item in
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                          to: nil, from: nil, for: nil)
                            if item == .calendar || item == .progress { visitedHistory = true }
                            tab = item
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: item.icon).font(.headline)
                                if !size.isAccessibilitySize {
                                    Text(item.title).font(.caption.bold())
                                }
                            }
                            .foregroundStyle(tab == item ? theme.ink : theme.dim)
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .contentShape(Rectangle())
                            .overlay(alignment: .top) {
                                if tab == item { Capsule().fill(theme.hit).frame(width: 32, height: 3) }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                        .accessibilityShowsLargeContentViewer {
                            Label(item.title, systemImage: item.icon)
                        }
                        .accessibilityIdentifier("tab.\(item.rawValue)")
                        .accessibilityAddTraits(tab == item ? .isSelected : [])
                    }
                }
            }
            .background(theme.base)
        }
    }

    private var account: some View {
        ScrollView {
            WorkoutCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("On this iPhone", systemImage: "iphone").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Your workouts are stored locally. Sync is off.")
                        .foregroundStyle(theme.dim)
                    Button("Backups", systemImage: "externaldrive") { showBackups = true }
                        .buttonStyle(WorkoutButtonStyle(variant: .primary))
                        .accessibilityHint("Export or restore a backup using Files")
                        .accessibilityIdentifier("account.backups")
                    Button("Bar and plates", systemImage: "dumbbell") { model.editor = .plates(nil) }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("account.plates")
                }
            }.padding()
        }
    }
}
