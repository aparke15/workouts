import SwiftUI
import WorkoutDomain
import WorkoutStore

private func duration(_ ms: Double) -> String {
    let seconds = Int(ms / 1000)
    if seconds >= 3600 {
        return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

struct HistoryView: View {
    let tab: WorkoutTab
    @Environment(\.workoutTheme) private var theme
    @Environment(TrainingModel.self) private var model
    @Environment(\.timeZone) private var zone
    /// The calendar's day, owned by the tabs so the week strip can open on today.
    @Binding var selected: Date
    /// The account's calendar mark. Nil keeps the plain dot.
    @State private var mark: CalendarMark?
    @State private var followHistory = false
    @Observable final class Cache {
        fileprivate var history: WorkoutHistory?
        fileprivate var revision: Load?
        fileprivate var failed = false
    }
    @FocusState private var searchFocus: String?
    let cache: Cache

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = zone
        return value
    }

    fileprivate struct Load: Equatable {
        let revision: Int
        let zone: TimeZone
    }

    var body: some View {
        @Bindable var model = model
        Group {
            if let history = cache.history {
                if tab == .calendar { contents(history) }
                else { progress(history) }
            } else if cache.failed {
                ContentUnavailableView {
                    Label("Couldn’t load history", systemImage: "calendar.badge.exclamationmark")
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
            } else {
                ProgressView("Loading history")
            }
        }
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .task(id: Load(revision: model.historyRevision, zone: calendar.timeZone)) { await load() }
        .task(id: model.historyRevision) {
            guard tab == .calendar, let prefs = try? await model.accountPreferences() else { return }
            mark = prefs.storedMark
        }
        .sheet(item: tab == .calendar ? $model.historyEditor : .constant(nil)) { target in
            NavigationStack {
                if let times = WorkoutTimes(workout: target.row) {
                    WorkoutTimeEditor(target: target, times: times, calendar: calendar)
                } else {
                    ContentUnavailableView("Couldn’t read workout times", systemImage: "clock.badge.exclamationmark")
                }
            }
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            .interactiveDismissDisabled(model.saving)
        }
    }

    private func load() async {
        let request = Load(revision: model.historyRevision, zone: calendar.timeZone)
        guard cache.revision != request else { return }
        cache.failed = false
        do {
            let loaded = try await model.history(LocalDates(calendar: calendar))
            try Task.checkCancellation()
            cache.history = loaded
            cache.revision = request
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            cache.history = nil
            cache.revision = nil
            cache.failed = true
        }
    }

    private func key(_ date: Date) -> String {
        LocalDates(calendar: calendar).dayKey(Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }

    private func progress(_ history: WorkoutHistory) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                // Use the journal’s own inset between the two Progress sections.
                VStack(spacing: 0) {
                    ProgressOverview(history: history) {
                        followHistory = true
                        reader.scrollTo("exercise-history", anchor: .top)
                    }
                        .padding(.horizontal)
                    if model.canOpenBodyJournal {
                        BodyMeasurementsView {
                            followHistory = false
                            reader.scrollTo("body.notice", anchor: .center)
                        }
                        .padding().id("body-measurements")
                    }
                }
                Group {
                    if history.exerciseHistories.isEmpty {
                        WorkoutCard {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("No exercise history").font(.title3.bold())
                                    .accessibilityIdentifier("progress.empty")
                                Text("Log a set to see your results here.").foregroundStyle(theme.dim)
                            }
                        }
                    } else {
                        ExerciseHistoryList(histories: history.exerciseHistories, focus: $searchFocus,
                                            allowsCorrections: true)
                    }
                }.padding().id("exercise-history")
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { followHistory = false }
            }
            // Keep the destination of an explicit jump when text or the map
            // reflows above it. A manual scroll immediately takes precedence.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if followHistory { reader.scrollTo("exercise-history", anchor: .top) }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height - geometry.contentInsets.bottom
            } action: { old, new in
                // A short history sits at the bottom until the keyboard reduces the viewport.
                if new < old, searchFocus == "history.search" {
                    reader.scrollTo("exercise-history", anchor: .top)
                }
            }
        }
    }

    private func contents(_ history: WorkoutHistory) -> some View {
        let byDay = Dictionary(uniqueKeysWithValues: history.days)
        let month = calendar.dateInterval(of: .month, for: selected)!.start
        let offset = calendar.component(.weekday, from: month) - 1
        let count = calendar.range(of: .day, in: .month, for: month)!.count
        let dates = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: month) }
        let total = dates.reduce(0) { $0 + (byDay[key($1)]?.count ?? 0) }
        let entries = byDay[key(selected)] ?? []
        return ScrollView {
            VStack(spacing: 12) {
                HStack {
                    shiftButton(-1, month)
                    Spacer()
                    Text(month, format: .dateTime.month(.wide).year())
                        .font(.headline)
                    Spacer()
                    shiftButton(1, month)
                }
                .buttonStyle(.borderless)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 3) {
                    ForEach(0..<7, id: \.self) { index in
                        Text(calendar.veryShortStandaloneWeekdaySymbols[index]).font(.caption).accessibilityHidden(true)
                    }
                    ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 1) }
                    ForEach(dates, id: \.self) { date in
                        let marks = byDay[key(date)]?.count ?? 0
                        let picked = calendar.isDate(date, inSameDayAs: selected)
                        Button { selected = date } label: {
                            VStack(spacing: 3) {
                                Text(String(calendar.component(.day, from: date))).bold(marks > 0)
                                CalendarMarkView(mark: mark, picked: picked).opacity(marks > 0 ? 1 : 0)
                            }
                            .frame(maxWidth: .infinity, minHeight: 45)
                            .foregroundStyle(picked ? theme.onInk : theme.ink)
                            .background(picked ? theme.ink : Color.clear, in: .rect(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(date, format: .dateTime.month(.wide).day()))
                        .accessibilityValue("\(marks) \(marks == 1 ? "workout" : "workouts")")
                        .accessibilityAddTraits(picked ? .isSelected : [])
                        .accessibilityIdentifier("calendar.\(key(date))")
                    }
                }
                Text("\(total) \(total == 1 ? "workout" : "workouts") this month")
                    .font(.subheadline).foregroundStyle(theme.dim)
                Divider()
                Text(selected, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                if entries.isEmpty { Text("No workouts").foregroundStyle(theme.dim) }
                ForEach(entries, id: \.id) { entry in
                    let name = entry["dayName"].text ?? "Workout"
                    let subtitle = entry["oneOff"] == true ? "One-off"
                        : "\(entry["programName"].text ?? "") · Week \(entry["week"].formatted)"
                    if let id = entry["workoutId"].key, let target = history.workouts[id] {
                        let time = duration(entry["activeMs"].number ?? 0)
                        Button { model.historyEditor = target } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(name).bold()
                                    Text(subtitle).font(.subheadline).foregroundStyle(theme.dim)
                                }
                                Spacer()
                                Text(time).monospacedDigit()
                                Image(systemName: "chevron.right").font(.caption)
                            }
                        }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityLabel("Edit \(name)")
                        .accessibilityValue("\(subtitle), \(time)")
                    } else {
                        VStack(alignment: .leading) {
                            Text(name).bold()
                            Text(subtitle).font(.subheadline).foregroundStyle(theme.dim)
                            let n = entry["sets"].int ?? 0
                            Text("\(n) \(n == 1 ? "set" : "sets") logged")
                        }
                    }
                }
            }
            .padding()
        }
    }

    private func shiftButton(_ months: Int, _ month: Date) -> some View {
        Button {
            if let next = calendar.date(byAdding: .month, value: months, to: month) { selected = next }
        } label: {
            Image(systemName: months < 0 ? "chevron.left" : "chevron.right").frame(width: 44, height: 44)
        }
        .accessibilityIdentifier(months < 0 ? "calendar.previous" : "calendar.next")
        .accessibilityLabel(months < 0 ? "Previous month" : "Next month")
    }
}

private struct WorkoutTimeEditor: View {
    @Environment(TrainingModel.self) private var model
    let target: FinishedWorkout
    @State private var draft: WorkoutTimeDraft
    @State private var deleting = false
    #if DEBUG
    @Environment(\.timeZone) private var historyZone
    #endif

    init(target: FinishedWorkout, times: WorkoutTimes, calendar: Calendar) {
        self.target = target
        // Snapshot even an autoupdating system zone when opening the sheet.
        var fixed = calendar
        fixed.timeZone = TimeZone(identifier: calendar.timeZone.identifier) ?? calendar.timeZone
        _draft = State(initialValue: WorkoutTimeDraft(times, dates: LocalDates(calendar: fixed)))
    }

    private func instant(_ field: Binding<String>) -> Binding<Date> {
        Binding {
            Date(timeIntervalSince1970: Double(draft.dates.fromLocalInput(field.wrappedValue) ?? 0) / 1000)
        } set: { date in
            field.wrappedValue = draft.dates.localInput(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        }
    }

    var body: some View {
        let times = draft.times
        let problem = times.problem(at: Double(TrainingModel.now))
        ThemedForm {
            Section {
                DatePicker("Started", selection: instant($draft.start)).workoutDateTint()
                DatePicker("Ended", selection: instant($draft.end)).workoutDateTint()
                LabeledContent("Active minutes") {
                    TextField("Minutes", text: Binding(
                        get: { draft.minutes ?? String(Int((times.activeMs / 60_000).rounded())) },
                        set: { draft.minutes = $0 }
                    ))
                    .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                    .accessibilityIdentifier("history.minutes")
                }.editsOnTap()
            } footer: {
                if let problem {
                    Text(problem).foregroundStyle(.themeBad)
                } else if draft.changed && draft.minutes == nil {
                    Text("Start to end is \(duration(times.activeMs)). Subtract any pauses from active minutes.")
                } else {
                    Text("Time working out · \(duration(times.activeMs))")
                }
            }
            #if DEBUG
            if TrainingModel.testing && ProcessInfo.processInfo.arguments.contains("-testPickerZone") {
                PickerZoneProbe(historyZone: historyZone, end: instant($draft.end).wrappedValue, row: target.row)
            }
            #endif
            Section {
                Button("Delete workout", role: .destructive) { deleting = true }
                    .buttonStyle(WorkoutButtonStyle(variant: .danger))
            } footer: {
                Text("The workout leaves the calendar. Your logged sets stay.").foregroundStyle(.themeDim)
            }
        }
        // SwiftUI retains the draft when the surrounding history changes zone.
        .environment(\.calendar, draft.dates.calendar)
        .environment(\.timeZone, draft.dates.calendar.timeZone)
        .navigationTitle("Edit workout")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.historyEditor = nil }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let workout = target
                    model.save(edit: .history) { tx, stamp in
                        try tx.updateWorkoutTimes(workout, change: .object(times.fields), stamp)
                    }
                }
                .disabled(!draft.changed || problem != nil)
            }
            ToolbarItem(placement: .keyboard) { DismissKeyboard() }
        }
        .disabled(model.saving)
        .alert("Delete this workout?", isPresented: $deleting) {
            Button("Keep workout", role: .cancel) {}
            Button("Delete", role: .destructive) {
                let workout = target
                // Offers Undo for a few seconds (WorkoutCorrections.swift).
                model.correct(.deleteWorkout(workout))
            }
        } message: {
            Text("Your logged sets will stay. You can undo right after deleting.")
        }
        .modifier(SaveFailureAlert(inEditor: true))
    }
}

#if DEBUG
/// Share the pickers' environment and read the actual binding. Only the
/// surrounding zone is mutable here. The test edits dates through DatePicker.
private struct PickerZoneProbe: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var zone
    let historyZone: TimeZone
    let end: Date
    let row: RecordValue

    var body: some View {
        let ms = Int64((end.timeIntervalSince1970 * 1000).rounded())
        let saved = "\(row["startedAt"].int ?? -1) \(row["endedAt"].int ?? -1)"
        Button("Switch to Los Angeles") {
            model.testHistoryZone = TimeZone(identifier: "America/Los_Angeles")
        }
        .accessibilityIdentifier("history.zone")
        .accessibilityValue(Text(verbatim: "\(historyZone.identifier) \(zone.identifier) \(calendar.timeZone.identifier) \(ms) \(saved)"))
    }
}
#endif
