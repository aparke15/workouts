import SwiftUI
import WorkoutDomain
import WorkoutStore

/// The first row of the Workout tab: this week's days with the calendar's
/// mark on the trained ones (web WeekStrip), and Log weight (web
/// QuickLogWeight). One row keeps the next workout high on the screen.
///
/// From xxLarge text on, the letters and dates go, as the tab bar's titles do
/// later. What's left keeps its height, and a long press shows it large.
/// `ProgramView` shows it below the program's days from xLarge on.
struct WorkoutWeek: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.timeZone) private var zone
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var size
    let openCalendar: () -> Void
    let logWeight: () -> Void
    /// Nil until read, and after a failed read: then the days show no marks.
    @State private var trained: (workouts: [Int], mark: CalendarMark?)?

    private var compact: Bool { size >= .xxLarge }

    private struct Load: Equatable {
        let revision: Int
        let zone: TimeZone
        let today: String
    }

    private var dates: LocalDates {
        #if DEBUG
        let zone = model.testHistoryZone ?? self.zone
        #endif
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        // Without a locale, iOS 26 names the days "Fri", not "Friday".
        calendar.locale = locale
        return LocalDates(calendar: calendar)
    }

    var body: some View {
        // Moves on when the app becomes active and at midnight.
        let now = model.recoveryClock, dates = dates
        let today = dates.dayKey(now)
        HStack(alignment: .top, spacing: 8) {
            strip(dates.week(from: dates.weekStart(now)), today: today, dates)
            if model.canOpenBodyJournal { weight }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: Load(revision: model.historyRevision, zone: dates.calendar.timeZone, today: today)) {
            let read = try? await model.week(at: now, dates)
            if !Task.isCancelled { trained = read }
        }
    }

    private func strip(_ days: [Int64], today: String, _ dates: LocalDates) -> some View {
        let total = trained?.workouts.reduce(0, +)
        let summary = total.map { "\($0) \($0 == 1 ? "workout" : "workouts")" }
        let names = dates.calendar.standaloneWeekdaySymbols.enumerated()
            .filter { (trained?.workouts[$0.offset] ?? 0) > 0 }.map(\.element)
        return Button(action: openCalendar) {
            HStack(spacing: 0) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    let date = Date(timeIntervalSince1970: Double(day) / 1000)
                    let current = dates.dayKey(day) == today
                    let count = trained?.workouts[index] ?? 0
                    Group {
                        if compact {
                            ZStack {
                                Circle().strokeBorder(current ? theme.ink : theme.line, lineWidth: current ? 2 : 1)
                                CalendarMarkView(mark: trained?.mark, dot: 12, side: 20).opacity(count > 0 ? 1 : 0)
                            }
                            .frame(maxWidth: 32, maxHeight: 32)
                        } else {
                            VStack(spacing: 3) {
                                Text(dates.calendar.veryShortStandaloneWeekdaySymbols[index])
                                    .font(.caption2).foregroundStyle(theme.dim)
                                Text(String(dates.calendar.component(.day, from: date)))
                                    .font(.footnote.weight(.semibold)).monospacedDigit()
                                    .lineLimit(1).fixedSize()
                                    .foregroundStyle(current ? theme.onInk : theme.ink)
                                    .padding(4).frame(minWidth: 26)
                                    .background(current ? theme.ink : .clear, in: Capsule())
                                CalendarMarkView(mark: trained?.mark, side: 14).opacity(count > 0 ? 1 : 0)
                                    .frame(height: 14)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                if !compact {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(theme.dim)
                }
            }
            .padding(.horizontal, 8)
            .modifier(WeekTile())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("This week")
        .accessibilityValue(([summary].compactMap { $0 } + names).joined(separator: ", "))
        .accessibilityHint("Opens the calendar")
        .accessibilityShowsLargeContentViewer {
            Label(summary.map { "This week: \($0)" } ?? "This week", systemImage: "calendar")
        }
        .accessibilityIdentifier("workout.week")
    }

    private var weight: some View {
        Button(action: logWeight) {
            VStack(spacing: 4) {
                Image(systemName: "scalemass").font(.system(size: 18, weight: .semibold))
                if !compact {
                    Text("+ weight").font(.caption2.bold()).fixedSize()
                }
            }
            .frame(minWidth: 44)
            .padding(.horizontal, 6)
            .modifier(WeekTile(expand: false))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Log weight")
        .accessibilityShowsLargeContentViewer { Label("Log weight", systemImage: "scalemass") }
        .accessibilityIdentifier("workout.logWeight")
    }
}

private struct WeekTile: ViewModifier {
    var expand = true
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        content
            .padding(.vertical, 6)
            .frame(maxWidth: expand ? .infinity : nil, minHeight: 45, maxHeight: .infinity)
            .foregroundStyle(theme.ink)
            .background(theme.panel, in: shape)
            .overlay(shape.strokeBorder(theme.line))
            .contentShape(shape)
    }
}

/// The weigh-in form on its own, over the Workout tab. Progress shows what was saved.
struct QuickWeightLog: ViewModifier {
    @Environment(TrainingModel.self) private var model
    @Environment(\.timeZone) private var zone
    @Binding var presented: Bool
    @State private var review: Review?
    @State private var failed = false

    private struct Review: Identifiable {
        let id = UUID()
        let journal: BodyJournal
        let days: BodyDay
    }

    func body(content: Content) -> some View {
        content
            .task(id: presented) {
                guard presented else { return }
                await open()
                presented = false
            }
            .sheet(item: $review) { shown in
                BodyEditor(journal: shown.journal, date: Date(timeIntervalSince1970: Double(TrainingModel.now) / 1000),
                           unit: shown.journal.unit, days: shown.days) { action in
                    _ = try await model.bodyJournal(action, reviewing: shown.journal, days: shown.days)
                    review = nil
                    // Progress may already have its own copy of the journal.
                    model.historyRevision += 1
                    UIAccessibility.post(notification: .announcement, argument: "Weight saved.")
                } stale: {
                    await open()
                }
                .interactiveDismissDisabled(model.saving)
            }
            .alert("Couldn’t open body weight", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: { Text("Nothing was changed. Try again.") }
    }

    private func open() async {
        #if DEBUG
        let days = BodyDay(zone: model.testHistoryZone ?? zone)
        #else
        let days = BodyDay(zone: zone)
        #endif
        do { review = Review(journal: try await model.bodyJournal(days: days), days: days) }
        catch {
            review = nil
            failed = !Task.isCancelled
        }
    }
}

/// For two weeks after the last program ended with nothing queued (web
/// NoCurrent): what comes next, and how it went.
struct FinishedProgramCard: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    let entry: ProgramEntry
    let lineup: ProgramLineup

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Label("Done. Nice work.", systemImage: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(theme.hitText)
                    if !model.canEditPrograms {
                        Text("Your trainer sets up what comes next.").foregroundStyle(theme.dim)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if model.canEditPrograms {
                    Button("Start next program") { model.editor = .finished(entry, lineup, startNext: true) }
                        .buttonStyle(WorkoutButtonStyle(variant: .primary))
                        .accessibilityIdentifier("workout.startNext")
                }
                Button("Program results") { model.editor = .finished(entry, lineup, startNext: false) }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("workout.results")
                if model.canEditPrograms {
                    Button("All programs") { model.editor = .programs(lineup) }
                        .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workout.finished")
    }
}
