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
    @State private var selected = Date(timeIntervalSince1970: Double(TrainingModel.now) / 1000)
    /// The account's calendar mark. Nil keeps the plain dot.
    @State private var mark: CalendarMark?
    @Observable final class Cache {
        fileprivate var history: WorkoutHistory?
        fileprivate var revision: Load?
        fileprivate var failed = false
    }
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
                    ProgressOverview(history: history) { reader.scrollTo("exercise-history", anchor: .top) }
                        .padding(.horizontal)
                    BodyMeasurementsView { reader.scrollTo("body.notice", anchor: .center) }
                        .padding().id("body-measurements")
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
                        RepsHistoryList(histories: history.exerciseHistories).tint(theme.ink)
                    }
                }.padding().id("exercise-history")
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
        Form {
            Section {
                DatePicker("Started", selection: instant($draft.start))
                DatePicker("Ended", selection: instant($draft.end))
                LabeledContent("Active minutes") {
                    TextField("Minutes", text: Binding(
                        get: { draft.minutes ?? String(Int((times.activeMs / 60_000).rounded())) },
                        set: { draft.minutes = $0 }
                    ))
                    .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                    .accessibilityIdentifier("history.minutes")
                }
            } footer: {
                if let problem {
                    Text(problem).foregroundStyle(.red)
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
            } footer: {
                Text("The workout leaves the calendar. Your logged sets stay.")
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
                model.save(edit: .history) { tx, stamp in try tx.deleteWorkout(workout, stamp) }
            }
        } message: {
            Text("Your logged sets will stay. You can’t undo this deletion.")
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

private struct RepsHistoryList: View {
    @Environment(\.workoutTheme) private var theme
    let histories: [RepsHistory]

    private func result(_ log: RecordValue, session: RepsHistory.Session) -> String {
        let side = session.perSide ? " per side" : ""
        if session.metric == "time" {
            return log["actualTime"].number == nil ? "Done" : "\(log["actualTime"].formatted) seconds\(side)"
        }
        if session.metric == "interval" { return log.intervalResult }
        let reps = "\(log["actualReps"].formatted) reps\(side)"
        if session.metric == "weight_reps", log.has("actualWeight") {
            let suffix = session.weightPerSide ? " per side" : ""
            return "\(log["actualWeight"].formatted) \(session.sourceUnit)\(suffix) × \(reps)"
        }
        return reps
    }

    private func metricName(_ metric: String) -> String {
        switch metric {
        case "weight_reps": "Weight and reps"
        case "reps_only": "Reps only"
        case "time": "Timed"
        default: "Interval"
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text(histories.allSatisfy { $0.metric == "reps_only" && !$0.mixed }
                 ? "Reps only · All dates" : "Exercise history · All dates")
                .font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(histories) { item in
                DisclosureGroup {
                    if item.metric != "interval" {
                        ExerciseGuideButton(name: item.name, identifier: "guide.progress.\(item.name)")
                    }
                    ForEach(item.sessions) { session in
                        VStack(alignment: .leading, spacing: 4) {
                            let day = Date(timeIntervalSince1970: session.date / 1000)
                            Text("\(session.program) · Week \(session.week) · \(day.formatted(date: .abbreviated, time: .omitted))")
                                .font(.subheadline).foregroundStyle(theme.dim)
                            if item.mixed { Text(metricName(session.metric)).font(.subheadline) }
                            let warmups = session.logs.filter { $0["type"] == "warmup" }
                            let work = session.logs.filter { $0["type"] != "warmup" }
                            Text("Work sets · \(work.count)").font(.subheadline)
                            if session.volume > 0 {
                                Text("Volume · \(RecordValue.numeric(session.volume).formatted) \(item.unit)")
                            }
                            ForEach(warmups + work, id: \.id) { log in
                                let type = log["type"].text.map { " · " + SetChoice.named($0).title } ?? ""
                                Text("\(result(log, session: session))\(type)")
                                    .foregroundStyle(log["type"] == "warmup" ? Color.secondary : Color.primary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.vertical, 6)
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.name).font(.headline)
                        if item.mixed { Text("Shared history · Latest metric · \(metricName(item.metric))") }
                        if item.metric == "weight_reps", let top = item.topWeight {
                            let load = top.weightPerSide ? " per side" : ""
                            let amount = top.repsPerSide ? " per side" : ""
                            Text("Top · \(RecordValue.numeric(top.weight).formatted) \(item.unit)\(load) × \(RecordValue.numeric(top.reps).formatted)\(amount)")
                        } else if item.metric == "interval", let best = item.bestRounds {
                            let extra = best.extra.map { " + \(RecordValue.numeric($0).formatted) reps" } ?? ""
                            Text("Best · \(RecordValue.numeric(best.rounds).formatted) rounds\(extra)")
                        } else if (item.metric == "time" || item.metric == "interval"), let best = item.longest {
                            let side = item.sessions.first { $0.longest == best }?.perSide == true
                            Text("Best · \(RecordValue.numeric(best).formatted) seconds\(side ? " per side" : "")")
                        } else if item.metric != "time", let best = item.best {
                            Text("Best · \(RecordValue.numeric(best).formatted) reps")
                        }
                    }.frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("history.exercise.\(item.name)")
                }
            }
        }
    }
}
