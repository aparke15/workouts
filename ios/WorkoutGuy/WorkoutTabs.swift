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

struct WorkoutTabs: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    @Binding var tab: WorkoutTab
    @Binding var showBackups: Bool
    let lineup: ProgramLineup
    let programs: [TrainingProgram]
    @State private var history = HistoryView.Cache()
    @State private var calendarDay = Self.today
    @State private var loggingWeight = false
    @State private var barHeight: CGFloat = 0

    private static var today: Date { Date(timeIntervalSince1970: Double(TrainingModel.now) / 1000) }

    private var week: WorkoutWeek {
        WorkoutWeek {
            calendarDay = Self.today
            tab = .calendar
        } logWeight: {
            loggingWeight = true
        }
    }

    private var pages: some View {
        // Use the system tab containers to retain scroll and editor state.
        // Hiding a List with opacity still exposes its UIKit cells to VoiceOver.
        // TabView hosts each page on its own system background. Keep the
        // chosen base behind the page's text, even for custom palettes.
        TabView(selection: $tab) {
            VStack(spacing: 0) {
                if let notice = model.recoveryNotice {
                    ProgramRecoveryNotice(notice: notice, lineup: lineup)
                }
                if lineup.schedule.entries.isEmpty {
                    NewProgramView(lineup: lineup, week: week, showBackups: $showBackups)
                } else {
                    ProgramView(lineup: lineup, programs: programs, week: week, showBackups: $showBackups)
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.base)
            .modifier(QuickWeightLog(presented: $loggingWeight))
            .tag(WorkoutTab.workout)
            .toolbar(.hidden, for: .tabBar)
            ForEach([WorkoutTab.progress, .calendar], id: \.self) { page in
                HistoryView(tab: page, selected: $calendarDay, cache: history)
                    #if DEBUG
                    .transformEnvironment(\.timeZone) { [zone = model.testHistoryZone] value in
                        if let zone { value = zone }
                    }
                    #endif
                    .background(theme.base)
                    .tag(page)
                    .toolbar(.hidden, for: .tabBar)
            }
            AccountView(showBackups: $showBackups)
                .background(theme.base)
                .tag(WorkoutTab.account)
                .toolbar(.hidden, for: .tabBar)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            pages
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 0) {
                    ForEach(WorkoutTab.allCases, id: \.self) { item in
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                          to: nil, from: nil, for: nil)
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
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
        }
        .background(theme.base)
        .preference(key: BottomBarHeight.self, value: barHeight)
    }
}
