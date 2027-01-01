import SwiftUI
import WorkoutDomain
import WorkoutStore

struct DaySection: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram
    let day: RecordValue
    let week: Int
    let context: String?
    let suggested: Bool
    var lineup: ProgramLineup?

    @State private var expanded = false
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        if lineup == nil {
            Section {
                exercises
                if let note = day["notes"].text { Text(note).foregroundStyle(.themeDim) }
            } header: {
                Text(name).font(.headline).textCase(nil).foregroundStyle(.themeDim)
            }
        } else {
            WorkoutCard(active: suggested) {
                VStack(alignment: .leading, spacing: 10) {
                    if training.exercises.isEmpty {
                        Text(name).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        if let context { Text(context).font(.subheadline) }
                    } else {
                        Button {
                            expanded.toggle()
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if suggested {
                                        Label("Up next", systemImage: "arrow.right.circle")
                                            .font(.subheadline.bold()).foregroundStyle(theme.hitText)
                                    }
                                    Text(name).font(.title3.bold())
                                    if let context { Text(context).font(.subheadline) }
                                    let count = training.exercises.count
                                    Text("\(count) \(count == 1 ? "exercise" : "exercises") \u{00B7} \(training.plans.count) \(training.plans.count == 1 ? "set" : "sets")")
                                        .font(.subheadline).foregroundStyle(theme.dim)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                    .foregroundStyle(theme.dim).accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                        .accessibilityHint("Show or hide exercises and editing controls")
                        .accessibilityIdentifier("workout.preview.\(day.id.string ?? name)")
                    }
                    actions
                    if expanded || training.exercises.isEmpty {
                        Divider()
                        if let note = day["notes"].text, !note.isEmpty {
                            Text(note).foregroundStyle(theme.dim).fixedSize(horizontal: false, vertical: true)
                        }
                        if training.exercises.isEmpty && week != program.progress.currentWeek {
                            Text("No sets planned for week \(week).").foregroundStyle(theme.dim)
                        }
                        exercises
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small))
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var actions: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        let id = program.program.id
        let supported = training.supportsPhoneLogging
        let state = program.progress.skipState(day: day.id, week: week)
        let current = week == program.progress.currentWeek
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return layout {
            if !supported, training.next != nil {
                Text("This day contains a set the phone cannot log.")
            } else if training.next != nil {
                Button {
                    let dayID = day.id, number = week
                    model.save { tx, stamp in
                        try tx.startWorkout(program: id, day: dayID, week: number, stamp)
                    }
                } label: {
                    WorkoutActionLabel(title: current ? "Start workout" : "Start week \(week) workout", icon: "play.fill")
                }
                .accessibilityLabel((context.map { "Start \(name), \($0)" } ?? "Start \(name)") + (current ? "" : ", week \(week)"))
                .buttonStyle(WorkoutButtonStyle(variant: suggested ? .primary : .secondary, size: .small))
            } else if case .skipped = state {
                Label(current ? "Skipped this week" : "Skipped in week \(week)", systemImage: "forward.end")
            } else if !training.plans.isEmpty {
                Label(current ? "Done this week" : "Done in week \(week)", systemImage: "checkmark.circle")
            }
            if let lineup {
                WorkoutSkipControls(lineup: lineup, program: program, day: day, week: week, state: state)
            }
        }
        .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small))
    }

    private var exercises: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        let id = program.program.id
        let supported = training.supportsPhoneLogging
        let current = lineup == nil || week == program.progress.currentWeek
        return Group {
            ForEach(training.exercises, id: \.id) { exercise in
                let sets = training.plans.filter { $0["exerciseId"].key == exercise.id }
                let plans = sets.filter { training.logs[$0.id] == nil }
                VStack(alignment: .leading, spacing: 6) {
                    Text(training.title(exercise)).font(.headline).fixedSize(horizontal: false, vertical: true)
                    let controls = Group {
                        if model.canEditPrograms, current, supported {
                            Button {
                                model.editor = .editExercise(id, exercise)
                            } label: {
                                Text("Edit").frame(minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .tint(theme.ink)
                            .accessibilityLabel("Edit \(training.title(exercise))")
                            .accessibilityIdentifier("exercise.edit.\(exercise.id.string ?? "")")
                        }
                        if model.canEditPrograms, current, supported, let metric = exercise.phoneMetric, metric != .interval {
                            let last = SetChoice.named(SetRules.lastSetFor(metric.rawValue, exercise["lastSet"].text))
                            Menu {
                                ForEach([SetChoice.normal] + SetRules.allowedLastSet(metric.rawValue).compactMap(SetChoice.init(rawValue:)), id: \.self) { option in
                                    Button(option.title) {
                                        model.save { tx, stamp in
                                            try tx.planLastSet(program: id, exercise: exercise, type: option, stamp)
                                        }
                                    }.accessibilityHint(option.hint)
                                }
                            } label: {
                                Text("Last set · \(last.title)").frame(minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .tint(theme.ink)
                            .accessibilityLabel("\(training.title(exercise)), last set each week, \(last.title)")
                        }
                        if exercise["metric"] != "interval", let title = exercise["name"].text {
                            ExerciseGuideButton(name: title, identifier: "guide.program.\(exercise.id.string ?? title)")
                        }
                    }
                    // One row when it fits. A small phone with large text gets a column.
                    if size.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 6) { controls }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { controls }
                            VStack(alignment: .leading, spacing: 0) { controls }
                        }
                    }
                    ForEach(supported ? sets : [], id: \.id) { plan in
                        if let log = training.logs[plan.id] {
                            let actual = log["done"] == true ? log.actualSummary(for: exercise) : "Skipped"
                            HStack {
                                Text("Set \(plan["setNumber"].formatted) · \(actual)").font(.subheadline)
                                    .accessibilityIdentifier("week.actual.\(plan.id.string ?? "")")
                                if lineup != nil, exercise.phoneMetric != nil {
                                    Spacer(minLength: 0)
                                    Button {
                                        model.editor = .correction(.completed(log))
                                    } label: {
                                        Label("Correct", systemImage: "square.and.pencil")
                                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                                    }
                                    .buttonStyle(.borderless)
                                    .tint(theme.ink)
                                    .accessibilityLabel("Correct \(training.title(exercise)), set \(plan["setNumber"].formatted)")
                                    .accessibilityIdentifier("week.correct.\(plan.id.string ?? "")")
                                }
                            }
                        } else {
                            Text(plan.plannedSummary(for: exercise, in: training.plans)).font(.subheadline)
                        }
                    }
                    if supported, !plans.isEmpty, exercise.phoneMetric != .interval {
                        Button {
                            model.editor = .goal(id, exercise, plans, training.plans)
                        } label: {
                            Text("Set manual goal").frame(minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .tint(theme.ink)
                    }
                    // Week-only or future sets, sides and permanent replacement (WorkoutCorrectionViews.swift).
                    if lineup != nil, supported, week >= program.progress.currentWeek,
                       let metric = exercise.phoneMetric {
                        let settings = !model.canEditPrograms ? "Sets"
                            : metric == .interval ? "Sets and replacement" : "Sets, sides and replacement"
                        Button {
                            model.editor = .correction(.exercise(program, exercise, week: week))
                        } label: {
                            Text(settings).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading).frame(minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .tint(theme.ink)
                        .accessibilityLabel("\(training.title(exercise)) \(settings.lowercased())")
                        .accessibilityIdentifier("exercise.settings.\(exercise.id.string ?? "")")
                    }
                }
                if model.canEditPrograms, current, let index = training.exercises.firstIndex(of: exercise), index + 1 < training.exercises.count {
                    let next = training.exercises[index + 1]
                    let linked = Supersets.linked(exercise, next)
                    Button {
                        model.save { tx, stamp in
                            try tx.linkToNext(program: id, day: day.id, week: week, exercise: exercise.id,
                                              next: next.id, link: !linked, stamp)
                        }
                    } label: {
                        WorkoutActionLabel(title: linked ? "Unlink superset" : "Superset with next",
                                           icon: linked ? "link.badge.plus" : "link")
                    }
                }
            }
            if model.canEditPrograms, current {
                Button {
                    expanded = true
                    model.editor = .exercise(id, day.id)
                } label: {
                    WorkoutActionLabel(title: "Add exercise", icon: "plus")
                }
                .accessibilityLabel(context.map { "Add exercise to \(name), \($0)" } ?? "Add exercise to \(name)")
            }
        }
    }
}
