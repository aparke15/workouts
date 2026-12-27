import SwiftUI
import WorkoutDomain

/// This section lives below the muscle map and journal. The clock shortcut
/// scrolls here without replacing the selected week or other Progress state.
struct ExerciseHistoryList: View {
    let histories: [RepsHistory]
    @Environment(\.workoutTheme) private var theme
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.scenePhase) private var phase
    let focus: FocusState<String?>.Binding
    var allowsCorrections = false
    @State private var query = ""
    @State private var metric: PhoneMetric?
    @State private var range: Range = .all
    @State private var selected: Selection?
    @State private var now = TrainingModel.now

    private struct Selection: Identifiable { let id: RecordKey }
    private enum Range: String, CaseIterable {
        case all = "All dates"
        case month = "4 weeks"
        case quarter = "12 weeks"
        case year = "1 year"

        func start(at now: Int64, calendar: Calendar) -> Double? {
            let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1000))
            let day: Date?
            switch self {
            case .all: return nil
            case .month: day = calendar.date(byAdding: .day, value: -27, to: today)
            case .quarter: day = calendar.date(byAdding: .day, value: -83, to: today)
            case .year: day = calendar.date(byAdding: .year, value: -1, to: today)
            }
            return day.map { $0.timeIntervalSince1970 * 1000 }
        }
    }

    private var filters: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return VStack(spacing: 8) {
            HStack {
                WorkoutField(label: "Find an exercise", id: "history.search",
                             prompt: size > .accessibility1 ? "Search" : "Find an exercise", text: $query, focus: focus)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.search).onSubmit { focus.wrappedValue = nil }
                if !query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                        .accessibilityIdentifier("history.clear")
                }
            }
            layout {
                Menu {
                    Picker("Logging method", selection: $metric) {
                        Text("All types").tag(PhoneMetric?.none)
                        ForEach([PhoneMetric.weighted, .repsOnly, .time, .interval], id: \.self) { value in
                            Text(HistoryText.metric(value.rawValue)).tag(Optional(value))
                        }
                    }
                } label: {
                    filterLabel(metric.map { HistoryText.metric($0.rawValue) } ?? "All types")
                }
                .accessibilityIdentifier("history.metric")
                Menu {
                    Picker("Period", selection: $range) {
                        ForEach(Range.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
                    }
                } label: { filterLabel(range.rawValue) }
                    .accessibilityIdentifier("history.range")
            }
        }
    }

    private func filterLabel(_ title: String) -> some View {
        HStack {
            Text(title).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.down").font(.caption.bold()).accessibilityHidden(true)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 44)
        .foregroundStyle(theme.ink)
        .background(theme.raised, in: .rect(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    var body: some View {
        let heading = histories.allSatisfy { $0.metric == "reps_only" && !$0.mixed } ? "Reps only" : "Exercise history"
        let rows = RepsHistory.search(histories, query: query, metric: metric, since: range.start(at: now, calendar: calendar))
        // Keep the focused field mounted as the keyboard and result count change.
        VStack(alignment: .leading, spacing: 12) {
            WorkoutCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(heading) · \(range.rawValue)").font(.headline).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("history.title")
                    RecentTraining(histories: histories, now: now)
                }
            }
            filters
            if rows.isEmpty {
                WorkoutCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No matching exercises").font(.headline).accessibilityIdentifier("history.noMatches")
                        Button("Clear search and filters") {
                            focus.wrappedValue = nil
                            query = ""
                            metric = nil
                            range = .all
                        }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                        .accessibilityIdentifier("history.reset")
                    }
                }
            } else {
                HistoryRows(rows, spacing: 16) { item in
                    Button {
                        focus.wrappedValue = nil
                        selected = Selection(id: item.id)
                    } label: {
                        ExerciseHistoryRow(history: item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("history.exercise.\(item.name)")
                    .accessibilityHint("Show charts, personal records and sessions")
                }
            }
        }
        .foregroundStyle(theme.ink)
        .onChange(of: phase) { if phase == .active { now = TrainingModel.now } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = TrainingModel.now }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in now = TrainingModel.now }
        .sheet(item: $selected) { selection in
            ExerciseHistorySheet(history: rows.first { $0.id == selection.id },
                                 period: range == .all ? nil : range.rawValue,
                                 allowsCorrections: allowsCorrections)
        }
    }
}

private struct RecentTraining: View {
    let histories: [RepsHistory]
    let now: Int64
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var zone
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        let activity = RepsHistory.activity(histories, at: now, dates: LocalDates(calendar: calendar))
        let latest = activity.last.map { "Last trained " + HistoryText.date($0, zone: zone) } ?? "No work sets yet"
        let days = activity.days == 1 ? "1 day" : "\(activity.days) days"
        Text("\(latest) · \(days) in the last 4 weeks")
            .font(.subheadline).foregroundStyle(theme.dim)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("history.activity")
    }
}

private struct ExerciseHistoryRow: View {
    let history: RepsHistory
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        WorkoutCard {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(history.name).font(.headline)
                    Text(HistoryText.sessionCount(history.sessions.count))
                        .font(.caption).foregroundStyle(theme.dim)
                    if let latest = history.sessions.first {
                        Text(HistoryText.latest(latest, unit: history.unit)).font(.subheadline)
                    }
                    if let best = HistoryText.highlight(history) {
                        Text(best).font(.subheadline.bold()).foregroundStyle(theme.hitText)
                    }
                    if history.mixed {
                        Text("Shared history · Latest metric · \(HistoryText.metric(history.metric))")
                            .font(.footnote).foregroundStyle(theme.dim)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !size.isAccessibilitySize, let measure = history.measures.first {
                    ExerciseSparkline(points: history.points(measure)).accessibilityHidden(true)
                }
                Image(systemName: "chevron.right").foregroundStyle(theme.dim).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
    }
}

/// Keep the first screen mounted when Dynamic Type relayout pushes rows
/// below the viewport. Long histories still load the remaining rows lazily.
struct HistoryRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let spacing: CGFloat
    let row: (Item) -> Row

    init(_ items: [Item], spacing: CGFloat, @ViewBuilder row: @escaping (Item) -> Row) {
        self.items = items
        self.spacing = spacing
        self.row = row
    }

    var body: some View {
        let initial = 8
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(items.prefix(initial), content: row)
            if items.count > initial {
                LazyVStack(alignment: .leading, spacing: spacing) {
                    ForEach(items.dropFirst(initial), content: row)
                }
            }
        }
    }
}
