import SwiftUI
import WorkoutDomain
import WorkoutStore

struct NewProgramView: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    let week: WorkoutWeek
    @Binding var showBackups: Bool
    @State private var creating = false
    @State private var inputs = ProgramCreation.Inputs()
    @State private var scroll = ScrollPosition()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if creating {
                    Button("Back", systemImage: "chevron.left") { creating = false }
                        .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                    WorkoutCard {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgramCreation(lineup: lineup, inputs: $inputs, cardScroll: $scroll)
                        }
                    }
                } else {
                    week
                    BackupNudge(showBackups: $showBackups)
                    OneOffButton()
                    if model.canEditPrograms {
                        Button("New Program", systemImage: "plus") { creating = true }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                            .accessibilityIdentifier("workout.newProgram")
                    }
                    DraftResumeButtons(lineup: lineup)
                        .buttonStyle(WorkoutButtonStyle(variant: .ghost))
                    RecentlyDeleted(lineup: lineup)
                }
            }.padding(.horizontal).padding(.bottom)
                .coordinateSpace(name: "program.form")
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollPosition($scroll)
    }
}

// SwiftUI's default label in a list can truncate at larger accessibility sizes.
struct WorkoutActionLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct OneOffButton: View {
    @Environment(TrainingModel.self) private var model
    var body: some View {
        Button { model.editor = .oneOff } label: {
            WorkoutActionLabel(title: "New Workout", icon: "bolt")
        }
        .buttonStyle(WorkoutButtonStyle(variant: .primary))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("workout.oneOff")
    }
}

struct ProgramView: View {
    @Environment(\.workoutTheme) private var theme
    @Environment(TrainingModel.self) private var model
    @Environment(\.dynamicTypeSize) private var size
    @State private var selection: WeekSelection?
    let lineup: ProgramLineup
    let programs: [TrainingProgram]
    let week: WorkoutWeek
    @Binding var showBackups: Bool

    private var pin: WeekSelection? {
        guard let selection, programs.contains(where: { selection.applies(to: $0) }) else { return nil }
        return selection
    }

    var body: some View {
        let browsing = pin
        let combined = programs.count > 1 && lineup.view == .combined
        let ended = programs.isEmpty ? lineup.schedule.justEnded(at: model.recoveryClock) : nil
        let list = combined || (programs.isEmpty && ended == nil)
        // Above them, the week would push Start workout off a small phone from this size on.
        let daysFirst = !programs.isEmpty && size >= .xLarge
        programContainer(list: list) {
            if !daysFirst { weekRow(list: list) }
            BackupNudge(showBackups: $showBackups)
            if let notice = model.copyNotice {
                Label(notice, systemImage: "checkmark.circle")
            } else if let id = model.createdInactive, let entry = lineup.schedule.entry(id), entry.status == .inactive {
                Label("\(entry.name) created. Find it under Inactive in Programs.", systemImage: "checkmark.circle")
            }
            RecentlyDeleted(lineup: lineup)
            if let ended {
                FinishedProgramCard(entry: ended, lineup: lineup)
            } else if programs.isEmpty {
                ThemedSection("No current program") {
                    Button(model.canEditPrograms ? "Choose or create a program" : "Choose a program") { model.editor = .programs(lineup) }
                }
            }
            if programs.count > 1 {
                Picker("Workouts", selection: Binding(get: { lineup.view }, set: { choice in
                    let review = lineup
                    model.save { tx, stamp in try tx.setWorkoutListView(choice, reviewing: review, stamp) }
                })) {
                    Text("By program").tag(WorkoutListView.programs)
                    Text("Combined").tag(WorkoutListView.combined)
                }
                .pickerStyle(.segmented)
            }
            if combined {
                Section {
                    ForEach(programs, id: \.program.id) { program in
                        summary(program)
                    }
                } footer: {
                    Text("Choose By program to edit days, exercises and goals.").foregroundStyle(.themeDim)
                }
                ThemedSection("This week’s workouts") {
                    ForEach(combinedDays, id: \.day.id) { item in
                        let state = item.program.progress.skipState(day: item.day.id, week: item.program.progress.currentWeek)
                        combinedRow(item, status: state)
                        WorkoutSkipControls(lineup: lineup, program: item.program, day: item.day,
                                            week: item.program.progress.currentWeek, state: state)
                    }
                }
            } else {
                ForEach(programs, id: \.program.id) { program in
                    let progress = program.progress
                    let week = browsing?.program == program.program.id ? browsing?.week ?? progress.currentWeek : progress.currentWeek
                    header(program, week: week)
                    let entry = lineup.schedule.current.first { $0.id == program.program.id }
                    let context = entry.map { "\($0.type.rawValue.capitalized) · \($0.name)" }
                    let next = progress.nextDay(week: week)?.id
                    ForEach(progress.days, id: \.id) { day in
                        DaySection(program: program, day: day, week: week,
                                   context: programs.count > 1 ? context : nil,
                                   suggested: day.id == next, lineup: lineup)
                    }
                }
            }
            if daysFirst { weekRow(list: list) }
            ForEach(programs, id: \.program.id) { program in
                if combined || browsing?.program != program.program.id || browsing?.week != program.progress.currentWeek - 1 {
                    PreviousWorkoutSkips(lineup: lineup, program: program)
                }
            }
            if !programs.isEmpty {
                Button("Manage programs", systemImage: "list.bullet.rectangle") { model.editor = .programs(lineup) }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
            }
            OneOffButton()
        }
        .onChange(of: browsing) { if browsing == nil { selection = nil } }
        .onChange(of: combined) { if combined { selection = nil } }
        .contentMargins(.top, 0, for: .scrollContent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let receipt = model.snapshot?.workoutSkip {
                WorkoutSkipNotice(receipt: receipt, lineup: lineup).id(receipt.id)
            }
        }
    }

    @ViewBuilder private func weekRow(list: Bool) -> some View {
        if list {
            // A list clips its rows' corners, but not a header.
            Section {} header: {
                week.textCase(nil).listRowInsets(EdgeInsets())
            }
        } else {
            week
        }
    }

    // Keep the expanded cards in the SwiftUI hierarchy while Dynamic Type
    // reflows them. A recycling list can detach controls as a day grows.
    @ViewBuilder
    private func programContainer<Content: View>(list: Bool, @ViewBuilder content: () -> Content) -> some View {
        if list {
            ThemedList { content() }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content() }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
            }
        }
    }

    private func summary(_ program: TrainingProgram) -> some View {
        let id = program.program.id
        let entry = lineup.schedule.current.first { $0.id == id }
        let progress = program.progress
        return VStack(alignment: .leading, spacing: 4) {
            Text("Current \(entry?.type.rawValue ?? "") program").font(.subheadline).foregroundStyle(theme.dim)
            Text(entry?.name ?? "").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Week \(progress.currentWeek) of \(progress.weeks)")
            if let next = lineup.schedule.next(after: id) { Text("Queued next · \(next.name)") }
        }
    }

    private func combinedRow(_ item: ScheduledDay, status: WorkoutSkipState) -> some View {
        let day = item.day.id
        let name = item.day["name"].text ?? ""
        let id = item.program.program.id
        let week = item.program.progress.currentWeek
        let training = item.program.day(day, week: week)
        let supported = training.supportsPhoneLogging
        let state: String
        if case .skipped = status { state = "Skipped" }
        else { state = item.done ? "Done" : (item.suggested ? "Up next" : "Planned") }
        return Button {
            model.save { tx, stamp in
                try tx.startWorkout(program: id, day: day, week: week, stamp)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(item.context).foregroundStyle(.themeDim)
                if case .skipped = status {
                    Label("Skipped", systemImage: "forward.end")
                } else if item.done {
                    Label("Done", systemImage: "checkmark.circle")
                } else if !supported {
                    Text("Use the web app to log this day.")
                } else {
                    Label(item.suggested ? "Start · Up next" : "Start workout", systemImage: "play.fill")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(item.done || !supported)
        .accessibilityLabel(item.done || !supported ? "\(name), \(item.context)" : "Start \(name), \(item.context)")
        .accessibilityValue(item.done || supported ? state : "Use the web app to log this day")
    }

    @ViewBuilder private func header(_ program: TrainingProgram, week: Int) -> some View {
        let id = program.program.id
        let entry = lineup.schedule.current.first { $0.id == id }
        let name = entry?.name ?? ""
        WorkoutCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    summary(program)
                    Spacer(minLength: 0)
                    if model.canEditPrograms {
                        Button { model.editor = .editProgram(id, lineup) } label: {
                            Image(systemName: "pencil").font(.headline)
                        }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false))
                        .accessibilityLabel("Edit program, \(name)")
                        .accessibilityIdentifier("program.edit.\(entry?.type.rawValue ?? "strength")")
                    }
                }
                ProgramWeekPicker(program: program, week: week, selection: $selection)
                if program.progress.currentWeek == week {
                    if program.progress.finalWeekComplete {
                        let length = program.progress.weeks
                        Label(week == length ? "Program complete" : "Final week complete", systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(theme.hitText)
                        if length + (program.program["cycleWeeks"].int ?? length) <= Limits.weeks {
                            Button("Add a cycle", systemImage: "repeat") {
                                if model.canEditPrograms {
                                    model.editor = .editProgram(id, lineup, repeatCycle: true)
                                } else {
                                    let review = lineup
                                    model.save(edit: .programStructure) { tx, stamp in
                                        try tx.addProgramCycle(id, reviewing: review, stamp)
                                    }
                                }
                            }
                            .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .small))
                            .accessibilityIdentifier("program.cycle.\(entry?.type.rawValue ?? "strength")")
                        }
                    }
                    if model.canEditPrograms {
                        Button { model.editor = .day(id) } label: {
                            WorkoutActionLabel(title: "Add day", icon: "plus")
                        }
                        .accessibilityLabel(programs.count > 1 ? "Add day to \(name), \(entry?.type.rawValue ?? "")" : "Add day")
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                    }
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private struct ScheduledDay {
        let program: TrainingProgram
        let day: RecordValue
        let context: String
        let suggested, done: Bool
    }

    private var combinedDays: [ScheduledDay] {
        var rows = [ScheduledDay]()
        for (program, entry) in zip(programs, lineup.schedule.current) {
            let progress = program.progress
            let week = progress.currentWeek
            let next = progress.nextDay(week: week)?.id
            for day in progress.days where !progress.plansFor(day: day.id, week: week).isEmpty {
                rows.append(.init(program: program, day: day,
                                  context: "\(entry.type.rawValue.capitalized) · \(entry.name) · Week \(week)",
                                  suggested: day.id == next, done: progress.complete(day: day.id, week: week)))
            }
        }
        return rows.filter { !$0.done } + rows.filter(\.done)
    }
}
