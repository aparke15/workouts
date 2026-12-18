import SwiftUI
import WorkoutDomain
import WorkoutStore

struct NewProgramView: View {
    let lineup: ProgramLineup

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                OneOffButton()
                RecentlyDeleted(lineup: lineup)
                WorkoutCard {
                    VStack(alignment: .leading, spacing: 10) {
                        ProgramCreation(lineup: lineup)
                    }
                    .textFieldStyle(.roundedBorder)
                    .buttonStyle(CreationButtonStyle())
                }
                HomeTools()
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            }.padding(.horizontal).padding(.bottom)
        }
        .scrollDismissesKeyboard(.immediately)
    }
}

// Keep the disabled action legible at both appearances and all text sizes.
private struct CreationButtonStyle: ButtonStyle {
    @Environment(\.workoutTheme) private var theme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 45)
            .foregroundStyle(enabled ? theme.onInk : theme.dim)
            .background(enabled ? (configuration.isPressed ? theme.inkPressed : theme.ink) : theme.raised,
                        in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}

private struct HomeTools: View {
    @Environment(TrainingModel.self) private var model

    var body: some View {
        Button("Program files", systemImage: "doc") { model.showProgramFiles = true }
            .accessibilityIdentifier("workout.files")
            .accessibilityHint("Import a program or export one from this iPhone")
        Button("Bar and plates", systemImage: "dumbbell") { model.editor = .plates(nil) }
    }
}

private struct OneOffButton: View {
    @Environment(TrainingModel.self) private var model
    var body: some View {
        Button { model.editor = .oneOff } label: {
            HStack {
                Image(systemName: "bolt").accessibilityHidden(true)
                Text("Start one-off workout").fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: .primary))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("workout.oneOff")
    }
}

struct ProgramView: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    let programs: [TrainingProgram]

    var body: some View {
        List {
            if let notice = model.copyNotice {
                Label(notice, systemImage: "checkmark.circle")
            } else if let id = model.createdInactive, let entry = lineup.schedule.entry(id), entry.status == .inactive {
                Label("\(entry.name) created. Find it under Inactive in Programs.", systemImage: "checkmark.circle")
            }
            RecentlyDeleted(lineup: lineup)
            if programs.isEmpty {
                Section("No current program") {
                    Button("Choose or create a program") { model.editor = .programs(lineup) }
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
            if programs.count > 1, lineup.view == .combined {
                Section {
                    ForEach(programs, id: \.program.id) { program in
                        summary(program)
                    }
                } footer: {
                    Text("Choose By program to edit days, exercises and goals.")
                }
                Section("This week’s workouts") {
                    ForEach(combinedDays, id: \.day.id) { item in
                        let state = item.program.progress.skipState(day: item.day.id, week: item.program.progress.currentWeek)
                        combinedRow(item, status: state)
                        WorkoutSkipControls(lineup: lineup, program: item.program, day: item.day,
                                            week: item.program.progress.currentWeek, state: state)
                    }
                }
            } else {
                ForEach(programs, id: \.program.id) { program in
                    header(program)
                    let progress = program.progress
                    let entry = lineup.schedule.current.first { $0.id == program.program.id }
                    let context = entry.map { "\($0.type.rawValue.capitalized) · \($0.name)" }
                    let week = progress.currentWeek
                    let next = progress.nextDay(week: week)?.id
                    ForEach(progress.days, id: \.id) { day in
                        DaySection(program: program, day: day, week: week,
                                   context: programs.count > 1 ? context : nil,
                                   suggested: day.id == next, lineup: lineup)
                    }
                }
            }
            ForEach(programs, id: \.program.id) { program in
                PreviousWorkoutSkips(lineup: lineup, program: program)
            }
            if !programs.isEmpty {
                Button("Manage programs", systemImage: "list.bullet.rectangle") { model.editor = .programs(lineup) }
            }
            OneOffButton()
            HomeTools()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let receipt = model.snapshot?.workoutSkip {
                WorkoutSkipNotice(receipt: receipt, lineup: lineup).id(receipt.id)
            }
        }
    }

    private func summary(_ program: TrainingProgram) -> some View {
        let id = program.program.id
        let entry = lineup.schedule.current.first { $0.id == id }
        let progress = program.progress
        return VStack(alignment: .leading, spacing: 4) {
            Text("Current \(entry?.type.rawValue ?? "") program").font(.subheadline).foregroundStyle(.secondary)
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
                Text(item.context).foregroundStyle(.secondary)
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

    @ViewBuilder private func header(_ program: TrainingProgram) -> some View {
        let id = program.program.id
        let progress = program.progress
        let entry = lineup.schedule.current.first { $0.id == id }
        let name = entry?.name ?? ""
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("Week \(progress.currentWeek) of \(progress.weeks)").foregroundStyle(.secondary)
                if let next = lineup.schedule.next(after: id) { Text("Queued next · \(next.name)") }
            }
            Button("Add day", systemImage: "plus") { model.editor = .day(id) }
                .accessibilityLabel(programs.count > 1 ? "Add day to \(name), \(entry?.type.rawValue ?? "")" : "Add day")
        } header: {
            if let entry { Text("Current \(entry.type.rawValue) program").textCase(nil) }
        }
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
